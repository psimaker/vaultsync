// Pending folder offers: query and accept folders shared by remote devices.
package bridge

import (
	"encoding/json"
	"errors"
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"github.com/syncthing/syncthing/lib/config"
	"github.com/syncthing/syncthing/lib/protocol"
	"github.com/syncthing/syncthing/lib/syncthing"
)

// PendingFolderInfo represents a folder offered by one or more remote devices.
type PendingFolderInfo struct {
	ID        string              `json:"id"`
	Label     string              `json:"label"`
	OfferedBy []PendingDeviceInfo `json:"offeredBy"`
}

// PendingDeviceInfo identifies a device that offered a pending folder.
type PendingDeviceInfo struct {
	DeviceID string `json:"deviceID"`
	Name     string `json:"name"`
	Time     string `json:"time"`
}

// GetPendingFoldersJSON returns a JSON array of folders offered by remote
// devices that have not yet been accepted (i.e. not configured locally).
// The folders, and the devices offering each, come in the same order on every
// call for the same offers (#342): see sortPendingFolders.
//
// Only a read of the offers that succeeded answers a list; "[]" means that
// nothing is offered. A stopped engine and a failed read answer
// {"error": …}, which no caller can take for a list: the app cuts its record
// of shares set aside with "Ignore for Now" down to the list it reads, and an
// empty list from a stopped engine made it forget every one of them — the
// automatic accept then took them once they were listed again (#464,
// decision 039). The error text names no folder, device or path.
func GetPendingFoldersJSON() string {
	mu.Lock()
	defer mu.Unlock()

	if !engineUpLocked() || stApp == nil || stApp.Internals == nil {
		return pendingFoldersError("syncthing not running")
	}

	pending, err := pendingFoldersRead(stApp.Internals, protocol.EmptyDeviceID)
	if err != nil {
		// The scan reads every offer, so the engine's error names no folder
		// or device; withoutPath drops what an OS error would carry.
		return pendingFoldersError("read pending folder offers: " + withoutPath(err).Error())
	}

	if len(pending) == 0 {
		return "[]"
	}

	// Build device name lookup from config.
	deviceNames := make(map[string]string)
	if stCfg != nil {
		for _, dev := range stCfg.Devices() {
			deviceNames[dev.DeviceID.String()] = dev.Name
		}
	}

	infos := make([]PendingFolderInfo, 0, len(pending))
	for folderID, pf := range pending {
		offers := make([]pendingOffer, 0, len(pf.OfferedBy))
		for devID, obs := range pf.OfferedBy {
			devIDStr := devID.String()
			offers = append(offers, pendingOffer{
				device: PendingDeviceInfo{
					DeviceID: devIDStr,
					Name:     deviceNames[devIDStr],
					Time:     obs.Time.Format("2006-01-02T15:04:05Z07:00"),
				},
				label: obs.Label,
			})
		}
		infos = append(infos, pendingFolderInfo(folderID, offers))
	}
	sortPendingFolders(infos)

	data, err := json.Marshal(infos)
	if err != nil {
		return pendingFoldersError("encode pending folder offers")
	}
	return string(data)
}

// pendingFoldersRead reads every offer the engine holds. A variable so tests
// can inject a failed read (#464).
var pendingFoldersRead = (*syncthing.Internals).PendingFolders

// pendingFoldersError encodes a failed read of the offers as {"error": …}.
func pendingFoldersError(msg string) string {
	data, err := json.Marshal(struct {
		Error string `json:"error"`
	}{Error: msg})
	if err != nil {
		return `{"error":"read pending folder offers failed"}`
	}
	return string(data)
}

// pendingOffer is one device's offer of a pending folder, with the label that
// device gives it.
type pendingOffer struct {
	device PendingDeviceInfo
	label  string
}

// pendingFolderInfo builds a folder's row from its offers, which arrive in
// map order: the engine keeps the offers of one folder in a map keyed by
// device. The devices are put in the order of their device IDs, and the
// folder takes the label of the first of them that gives one, so neither the
// list nor the label changes from one call to the next (#342). Not by the
// devices' names: the engine fills in a name when a device connects, and the
// user can edit it, and the label — which names the folder a share is
// accepted into — would then change with it.
func pendingFolderInfo(folderID string, offers []pendingOffer) PendingFolderInfo {
	slices.SortFunc(offers, func(a, b pendingOffer) int {
		return strings.Compare(a.device.DeviceID, b.device.DeviceID)
	})
	info := PendingFolderInfo{ID: folderID, OfferedBy: make([]PendingDeviceInfo, 0, len(offers))}
	for _, o := range offers {
		info.OfferedBy = append(info.OfferedBy, o.device)
		if info.Label == "" {
			info.Label = o.label
		}
	}
	return info
}

// sortPendingFolders puts the pending folders in the order of their IDs. The
// engine hands them out as a map, whose order differs from one call to the
// next; unsorted, the app's rows swapped places between two polls and every
// swap ran its automatic accept pass again (#342). The app lists them by name
// in the user's language (SyncthingManager.pendingFoldersInDisplayOrder),
// which Go cannot sort by without a collation library.
func sortPendingFolders(infos []PendingFolderInfo) {
	slices.SortFunc(infos, func(a, b PendingFolderInfo) int {
		return strings.Compare(a.ID, b.ID)
	})
}

// AcceptPendingFolder creates a new SendReceive folder with the given ID and
// path, and shares it with all devices that offered it. This is the counterpart
// to a remote device sharing a folder — the user picks a local directory and
// the folder is configured to sync with the offering peers.
//
// consentedPath is the path the user agreed to combine with the share (#552);
// an accept into any other path is refused. Without a consent, a target holding
// more than `.obsidian` is refused, as `VaultManager.isEmptyVaultListing` decides.
//
// root is the folder the user selected for their vaults. The share is only
// accepted into a direct subfolder of it (#270, see notDirectChildError).
// Syncthing checks the target again when it takes the accept from its queue
// (acceptTargetChangedSince, #517).
// Returns empty string on success, error message on failure.
func AcceptPendingFolder(folderID, label, path, root, consentedPath string) string {
	mu.Lock()
	defer mu.Unlock()

	if !engineUpLocked() || stApp == nil || stCfg == nil {
		return "syncthing not running"
	}

	if folderID == "" {
		return "folder ID is required"
	}

	// The folder changes still queued are copied before the configuration is
	// read, so none is missed by both reads (copyQueuedFolders).
	queued := copyQueuedFolders()
	queuedFoldersCopied()
	folders := stCfg.Folders()

	// Reject if folder already configured.
	if _, exists := folders[folderID]; exists {
		return "folder already exists"
	}
	// An accept of this share the bridge handed to the engine earlier and has
	// not seen reach the configuration is still queued: queueing a second
	// one could configure the share twice, or in another place than the one
	// the first accept chose (#341). An add of the ID still queued makes it a
	// folder already (#575). Nothing is created or queued for either.
	if q, ok := queued[folderID]; ok {
		if q.change == changeAccept {
			return folderAcceptNotConfirmed
		}
		return "folder already exists"
	}

	// The directory the accept is held to when Syncthing takes it (#517): the
	// one every check below reads through this place's one lookup, or for a
	// path not there yet, the one made.
	candidate := newPlace(path)
	checked, _ := candidate.directory()

	// Reject any path that is not a direct subfolder of the selected folder.
	// The client maps every share to `root/<name>`; this floor holds even if
	// it computed the selected folder itself or a path further down (#270).
	if msg := directChildRefusal(root, candidate); msg != "" {
		return msg
	}

	// Reject if this local path overlaps another configured folder's path —
	// the same directory, one inside it, or one containing it. Two folder IDs
	// on one directory makes Syncthing merge their contents and push the mix
	// back to every peer (issue #45); nesting is the same corruption one level
	// down: the outer folder scans the inner folder's files as its own content
	// and syncs them to its peers, and a peer deleting that stray copy then
	// propagates the deletion into the inner folder everywhere (#45 follow-up).
	// The local path is the safety boundary, so enforce it here as the hard
	// floor even if the client computed an overlapping path.
	for _, f := range folders {
		if msg := candidate.overlapWith(f.Path); msg != "" {
			return msg
		}
	}
	// A change still queued in the engine counts as a folder already, at the
	// path it puts its folder at: an accept (#341), an add or a path repair
	// (#575). That path is not in the configuration yet, and a share accepted
	// into it, or into a folder in or around it, would sync one directory with
	// it once both have landed (decision 001). The same comparison and the
	// same refusal as for a configured folder; a target a queued change is
	// headed for is taken, so the non-empty check below never has to judge
	// it, merge consent or not.
	if msg := queued.overlapError(candidate, ""); msg != "" {
		return msg
	}

	// A consent holds for the literal path it was given for, compared byte for
	// byte (#552); without one, a target that holds content is refused, since
	// syncing into it pushes the mix to every offering peer (#54).
	if consentedPath != "" && consentedPath != path {
		return mergeConsentForAnotherPath
	}
	if consentedPath == "" {
		if msg := nonEmptyTargetError(path); msg != "" {
			return msg
		}
	}
	acceptChecksPassed(folderID)

	// Look up which devices offered this folder. A failed read refuses the
	// accept: going ahead would create a local-only folder that no peer
	// shares, indistinguishable from a real accept, and the caller cannot
	// tell "no offer" from "could not read the offers" (#182). Only a
	// successful read that finds no offer — the offer was withdrawn between
	// listing and acceptance — still creates the folder with the local
	// device only; the user can share it manually later.
	if stApp.Internals == nil {
		return "read pending folder offers: engine internals unavailable"
	}
	offeringDevices, err := offeringDevicesFor(stApp.Internals, folderID)
	if err != nil {
		return fmt.Sprintf("read pending folder offers: %v", withoutPath(err))
	}

	// Ensure folder path exists.
	if err := os.MkdirAll(path, 0o700); err != nil {
		return fmt.Sprintf("create folder path: %v", withoutPath(err))
	}
	if checked == nil {
		if checked, err = os.Stat(path); err != nil {
			return fmt.Sprintf("read folder path: %v", withoutPath(err))
		}
	}

	// Build device list: local device + all offering devices.
	devices := []config.FolderDeviceConfiguration{
		{DeviceID: stMyID},
	}
	for _, devID := range offeringDevices {
		devices = append(devices, config.FolderDeviceConfiguration{
			DeviceID: devID,
		})
	}

	newFolder := config.FolderConfiguration{
		ID:               folderID,
		Label:            label,
		Path:             path,
		Type:             config.FolderTypeSendReceive,
		RescanIntervalS:  defaultRescanIntervalS,
		FSWatcherEnabled: true,
		FSWatcherDelayS:  10,
		AutoNormalize:    true,
		MaxConflicts:     10,
		IgnorePerms:      true, // iOS has no Unix permissions; prevents endless sync loops
		Devices:          devices,
	}

	// A vault removed and accepted again is not held to its record from before
	// the removal (#329, decision 084). The bridge's own refusals come before
	// this; one when Syncthing takes the accept (#517) leaves the ID unconfigured.
	forgetEarlierIndexLocked(folderID)
	engine := markInFlight(folderID, changeAccept, path)
	acceptMarkedInFlight(folderID)
	var refused atomic.Bool
	err = commitConfigLockedTaken(func(cfg *config.Configuration) {
		if acceptTargetChangedSince(path, checked, consentedPath == "", cfg.Folders) {
			refused.Store(true)
			return
		}
		cfg.Folders = append(cfg.Folders, newFolder)
	}, func() {
		// The engine has taken the change from its queue: it is in the
		// configuration now, or it was refused — by the check above (#517),
		// or by the engine, a second folder of one ID among its refusals.
		// Only from here on does the floor above see the folder itself
		// instead of the queued accept.
		clearInFlight(folderID, engine)
	})
	// After a wait that ended first, whether the accept is still queued is
	// read before the configuration: the engine clears the entry only once
	// it has swapped the configuration in, so an accept it takes between the
	// two reads is found by the second as configured, never answered as a
	// failure (#341). The Swift poll reads in the same order.
	stillQueued := err != nil && errors.Is(err, errWaitTimedOut) && acceptInFlight(folderID)
	acceptReadsMade(folderID)
	// The engine takes a change into its configuration first and then waits
	// for its services: an accept that reached the configuration before the
	// wait ended is accepted, whatever the services still do (#341, as for
	// a removal in #343). Only a folder at this accept's own path is this
	// accept: another one of the ID is an earlier accept that landed, and
	// this one was refused as its duplicate.
	if f, ok := stCfg.Folder(folderID); ok {
		if filepath.Clean(f.Path) != filepath.Clean(path) {
			return "folder already exists"
		}
		if err != nil {
			// The wait ended first. If the engine took the accept only
			// then, its late writer writes the file without mu and may not
			// have yet; "" says the accept is on disk (#465, decision 096).
			_ = stConfigWrites.write()
		}
		noteFolderStorageLocked(newFolder)
		return ""
	}
	if refused.Load() {
		// Taken and refused: nothing was applied or written.
		return acceptTargetChanged
	}
	if err == nil {
		// Applied and gone again, or never applied: nothing to confirm.
		return "accept did not reach the configuration"
	}
	if stillQueued {
		// Still queued behind another change. It lands once that one is
		// through, or it is refused then. The engine works through its
		// queue while it stops and saves what it applied, so it may also be
		// configured at the next start; only a stop that ends before the
		// change is taken loses it. Until it is taken every accept of the
		// share gets this answer.
		return folderAcceptNotConfirmed
	}
	return fmt.Sprintf("modify config: %v", err)
}

// mergeConsentForAnotherPath is how AcceptPendingFolder refuses an accept whose
// consent was given for another path than the one it is asked to sync in.
const mergeConsentForAnotherPath = "the merge was confirmed for another folder"

// acceptTargetChanged is how AcceptPendingFolder refuses an accept whose target
// changed before Syncthing took it (#517). It names no path.
const acceptTargetChanged = "the target folder changed before the accept was applied"

// acceptTargetChangedSince says whether an accept's target is no longer what
// AcceptPendingFolder checked (#517, decision 107). It runs on Syncthing's
// configuration loop: no bridge lock, and no configuration but folders.
func acceptTargetChangedSince(path string, checked os.FileInfo, needsEmpty bool, folders []config.FolderConfiguration) bool {
	// A folder that landed ahead at, in or around the path, by text only: the
	// check in the bridge holds every queued change by its resolved path (#575).
	candidate := foldPath(path)
	for _, f := range folders {
		if overlapByText(foldPath(f.Path), candidate) != "" {
			return true
		}
	}
	return acceptTargetReadRefuses(path, checked, needsEmpty)
}

// acceptTargetReadDeadline bounds the check's disk read. Syncthing's loop sees
// a stop only between changes, and a stop that outlasts its 10-second timeout
// leaves the loop behind, to save an older configuration later (#517).
var acceptTargetReadDeadline = 3 * time.Second

// acceptTargetReadsOut counts the check's disk reads that outlasted the
// deadline and have not returned; while one is out, every check refuses.
var acceptTargetReadsOut atomic.Int32

// acceptTargetMoved is the check's disk read: another directory at the path,
// or none, or more than `.obsidian` in a target that has to be empty. Tests
// replace it with a read that does not return.
var acceptTargetMoved = func(path string, checked os.FileInfo, needsEmpty bool) bool {
	now, err := os.Stat(path)
	if err != nil || !os.SameFile(checked, now) {
		return true
	}
	return needsEmpty && nonEmptyTargetError(path) != ""
}

// acceptTargetReadRefuses runs the disk read on its own goroutine and refuses
// when it finds the target changed, fails, or does not answer in time.
func acceptTargetReadRefuses(path string, checked os.FileInfo, needsEmpty bool) bool {
	if acceptTargetReadsOut.Load() > 0 {
		return true
	}
	read, done := acceptTargetMoved, make(chan bool, 1)
	go func() { done <- read(path, checked, needsEmpty) }()
	timer := time.NewTimer(acceptTargetReadDeadline)
	defer timer.Stop()
	select {
	case moved := <-done:
		return moved
	case <-timer.C:
		// A read that answered as the timer fired still counts.
		select {
		case moved := <-done:
			return moved
		default:
		}
		// Refused as a failed read. The late read reports to its channel only.
		acceptTargetReadsOut.Add(1)
		go func() {
			<-done
			acceptTargetReadsOut.Add(-1)
		}()
		return true
	}
}

// acceptMarkedInFlight runs in AcceptPendingFolder once the accept has passed
// every check and counts as in flight, right before it is handed to the
// engine. Tests use it to let the change ahead through at that point.
var acceptMarkedInFlight = func(folderID string) {}

// acceptChecksPassed runs in AcceptPendingFolder once the target has passed
// the consent and emptiness checks. Tests use it to replace the target there.
var acceptChecksPassed = func(folderID string) {}

// acceptReadsMade runs in AcceptPendingFolder once its commit has returned,
// between its read of the queue and its read of the configuration. Tests use
// it to have the engine take the accept in that instant, and to see that an
// answer came from the reads after the commit and not from a check before it.
var acceptReadsMade = func(folderID string) {}

// folderAcceptNotConfirmed is how AcceptPendingFolder answers an accept it
// handed to the engine and did not see reach the configuration within its
// wait, and every further accept of that share until it has (#341).
const folderAcceptNotConfirmed = "folder accept not confirmed yet"

// FolderAcceptNotConfirmedError returns the text AcceptPendingFolder answers
// such an accept with. The app tells it from a refusal — the accept may
// still land — and reads the text here instead of keeping a copy of it.
func FolderAcceptNotConfirmedError() string {
	return folderAcceptNotConfirmed
}

// AcceptInFlight reports whether an accept of the share the bridge answered
// with FolderAcceptNotConfirmedError is still waiting in the engine's queue.
// Once it is not, the share is configured — the accept landed — or it is
// not: the target's check (#517) or the engine refused it, or a stop lost it
// (#341). It takes no engine lock and never waits.
func AcceptInFlight(folderID string) bool {
	return acceptInFlight(folderID)
}

// folderChange is the kind of a folder change the bridge hands to the
// engine; each of them puts a folder at a path.
type folderChange uint8

const (
	changeAccept folderChange = iota
	changeAdd
	changeRepair
)

// queuedFolder is a folder change still in the engine's queue and the path
// it puts its folder at.
type queuedFolder struct {
	change folderChange
	path   string
}

// Folder changes handed to the engine and not yet taken from its queue, one
// per folder ID: accepts (#341), adds and path repairs (#575). Not under mu:
// the engine's configuration loop clears an entry while a call may hold mu.
var (
	foldersInFlightMu sync.Mutex
	foldersInFlight   = map[string]queuedFolder{}
	// foldersInFlightEngine counts the engines started, so that an entry is
	// cleared only by the engine its change was queued in.
	foldersInFlightEngine uint64
)

// inFlight reports which change of folderID is still queued, if one is.
func inFlight(folderID string) (folderChange, bool) {
	foldersInFlightMu.Lock()
	defer foldersInFlightMu.Unlock()
	queued, ok := foldersInFlight[folderID]
	return queued.change, ok
}

func acceptInFlight(folderID string) bool {
	change, ok := inFlight(folderID)
	return ok && change == changeAccept
}

// markInFlight enters the change and returns the engine it is queued in,
// which alone may clear it.
func markInFlight(folderID string, change folderChange, path string) uint64 {
	foldersInFlightMu.Lock()
	defer foldersInFlightMu.Unlock()
	foldersInFlight[folderID] = queuedFolder{change: change, path: path}
	return foldersInFlightEngine
}

// queuedFolders is a copy of the folder changes still queued in the engine,
// by folder ID.
type queuedFolders map[string]queuedFolder

// copyQueuedFolders copies the changes still queued. A floor that holds a
// path against them and against the configured folders takes the copy
// before it reads the configuration: the engine clears a change from the
// queue only once it has swapped it into the configuration, so a change it
// takes after the copy is in the copy, and one it took before is in the
// configuration read after it — never in neither, which would let a second
// folder into its directory (#341, decision 001). The floor runs under mu,
// so no change is queued between the two reads.
func copyQueuedFolders() queuedFolders {
	foldersInFlightMu.Lock()
	defer foldersInFlightMu.Unlock()
	queued := make(queuedFolders, len(foldersInFlight))
	for id, change := range foldersInFlight {
		queued[id] = change
	}
	return queued
}

// queuedFoldersCopied runs in AcceptPendingFolder, AddFolder and SetFolderPath
// right after copyQueuedFolders and before the configuration is read. Tests
// use it to have the engine take a queued change in that instant.
var queuedFoldersCopied = func() {}

// overlapError holds candidate against the path of every change in the copy,
// except the one of folder except, as against a configured folder: by where
// the paths lead as well as by their text (decision 102), with the refusal a
// configured folder gets. The comparison reads the disk; the copy keeps it
// out of the queue's lock, which the engine's configuration loop takes to
// clear a change it has taken.
func (q queuedFolders) overlapError(candidate *place, except string) string {
	paths := make([]string, 0, len(q))
	for id, change := range q {
		if id != except {
			paths = append(paths, change.path)
		}
	}
	slices.Sort(paths)
	for _, path := range paths {
		if msg := candidate.overlapWith(path); msg != "" {
			return msg
		}
	}
	return ""
}

// clearInFlight drops the entry of folderID once engine, the engine its
// change was queued in, has taken the change from its queue — unless another
// engine was started since. The commit's goroutine is not joined at a stop,
// so an earlier engine can report its change taken after a start, when the
// entry of folderID is a later change, still queued; cleared, its path would
// leave the overlap floors while it waits (#341).
func clearInFlight(folderID string, engine uint64) {
	foldersInFlightMu.Lock()
	defer foldersInFlightMu.Unlock()
	if engine != foldersInFlightEngine {
		return
	}
	delete(foldersInFlight, folderID)
}

// forgetFoldersInFlight drops every entry: a new engine has an empty queue,
// and a change the last one never took is gone with it. It runs at every
// start, which makes the started engine a new one for clearInFlight.
func forgetFoldersInFlight() {
	foldersInFlightMu.Lock()
	foldersInFlight = map[string]queuedFolder{}
	foldersInFlightEngine++
	foldersInFlightMu.Unlock()
}

// offeringDevicesFor lists the devices currently offering folderID. A
// variable so tests can inject a failed read of the pending offers (#182).
var offeringDevicesFor = func(internals *syncthing.Internals, folderID string) ([]protocol.DeviceID, error) {
	pending, err := internals.PendingFolders(protocol.EmptyDeviceID)
	if err != nil {
		return nil, err
	}
	var devices []protocol.DeviceID
	if pf, ok := pending[folderID]; ok {
		for devID := range pf.OfferedBy {
			devices = append(devices, devID)
		}
	}
	return devices, nil
}

// nonEmptyTargetError returns a non-empty error message when path exists and
// holds anything beyond Obsidian's `.obsidian` configuration folder — notes,
// a `.stfolder` sync marker, hidden leftovers all count as content, because
// syncing a share into them merges two content sets (#54). A missing path is
// fine (the accept creates it); an unreadable one is refused — emptiness that
// cannot be verified must not be assumed. Name comparison is
// case-insensitive: the iOS data volume is case-folding APFS. Mirror of the
// Swift `VaultManager.isEmptyVaultListing` rule — keep the two in lockstep.
func nonEmptyTargetError(path string) string {
	entries, err := os.ReadDir(path)
	if err != nil {
		if os.IsNotExist(err) {
			return ""
		}
		return fmt.Sprintf("read folder path: %v", withoutPath(err))
	}
	for _, entry := range entries {
		if !strings.EqualFold(entry.Name(), ".obsidian") {
			return "the target folder already contains files"
		}
	}
	return ""
}

// notDirectChildError returns a non-empty error message unless path is a
// direct subfolder of root, the folder the user selected for their vaults.
// Obsidian lists the direct subfolders of its folder as vaults and nothing
// else: a share synced into the folder itself, or two levels down, arrives in
// full and never shows up as a vault (#270). Both paths are cleaned first, so
// a name of "." or ".." cannot stand in for the selected folder or its parent.
//
// A direct subfolder is judged by where it leads (decision 102). The text is
// compared without regard to case, as before. Where both paths resolve the
// same way, the resolved path's parent must be the resolved selected folder.
// By file number, the directory above where the subfolder leads must be the
// selected folder; for a subfolder that is not there yet, the directory its
// parent names, which must be there. A path that is not absolute is judged
// by its text only.
func notDirectChildError(root, path string) string {
	return directChildRefusal(root, newPlace(path))
}

// directChildRefusal is notDirectChildError for a path the caller looks up
// once for the whole call.
func directChildRefusal(root string, candidate *place) string {
	if root == "" {
		return "the selected folder is required"
	}
	const refused = "the folder must be a direct subfolder of the selected folder"
	r := filepath.Clean(root)
	p := candidate.path
	if strings.EqualFold(p, r) || !strings.EqualFold(filepath.Dir(p), r) {
		return refused
	}
	if !filepath.IsAbs(r) || !candidate.abs {
		return ""
	}
	selected := newPlace(r)
	if rr, rp, ok := resolvedPair(selected, candidate); ok {
		fr, fp := foldPath(rr), foldPath(rp)
		if fp == fr || filepath.Dir(fp) != fr {
			return refused
		}
	}
	selectedDir, selectedExists := selected.directory()
	if !selectedExists {
		return ""
	}
	var above os.FileInfo
	aboveExists := false
	if _, exists := candidate.directory(); exists {
		// Built by hand: filepath.Join would clean the ".." away, and the
		// kernel's ".." is the parent of where the path leads.
		above, aboveExists = existingDirectory(p + string(filepath.Separator) + "..")
	} else if _, err := os.Lstat(p); errors.Is(err, fs.ErrNotExist) {
		// A path that is not there yet is made in the directory its parent
		// names.
		parent := filepath.Dir(p)
		if _, err := os.Lstat(parent); errors.Is(err, fs.ErrNotExist) {
			return refused
		}
		above, aboveExists = existingDirectory(parent)
	}
	if aboveExists && !os.SameFile(above, selectedDir) {
		return refused
	}
	return ""
}

// folderPathOverlapError returns a non-empty error message when candidate
// overlaps existing: the same directory, a directory inside it, or a directory
// containing it. Three verdicts decide, and any one of them refuses
// (decision 102):
//   - the text: both paths folded (foldPath) and compared as spelled, so a
//     folder whose directory is gone still counts (decision 082);
//   - the resolved text: both paths resolved the same way through their
//     nearest existing directory, then compared as the text is, so a link in
//     either path, the system's own `/var` and `/private/var` among them, is
//     followed;
//   - the file number: the directories the two paths name, where they exist,
//     each compared with the other and with the directories that hold the
//     other (place.directoriesAbove).
//
// The text is asked first, so a pair the text refused before keeps its
// message. A path that is not absolute is compared as text only: the working
// directory is never read for it. A caller that compares one new path with
// every configured folder makes it one place (newPlace) and asks
// place.overlapWith, so the new path is looked up once.
func folderPathOverlapError(existing, candidate string) string {
	return newPlace(candidate).overlapWith(existing)
}
