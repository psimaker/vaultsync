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
// allowNonEmpty must be false unless the user explicitly confirmed syncing
// into an existing directory that already holds content: accepting into a
// non-empty target merges two content sets and pushes the mix to every
// offering peer (#54). The floor treats a directory holding at most
// Obsidian's `.obsidian` configuration folder as empty — mirror of the Swift
// `VaultManager.isEmptyVaultListing` rule; the two layers must decide
// emptiness identically or a share refused above would slip through below.
//
// root is the folder the user selected for their vaults. The share is only
// accepted into a direct subfolder of it (#270, see notDirectChildError).
// Returns empty string on success, error message on failure.
func AcceptPendingFolder(folderID, label, path, root string, allowNonEmpty bool) string {
	mu.Lock()
	defer mu.Unlock()

	if !engineUpLocked() || stApp == nil || stCfg == nil {
		return "syncthing not running"
	}

	if folderID == "" {
		return "folder ID is required"
	}

	// Reject if folder already configured.
	if _, exists := stCfg.Folders()[folderID]; exists {
		return "folder already exists"
	}

	// Reject any path that is not a direct subfolder of the selected folder.
	// The client maps every share to `root/<name>`; this floor holds even if
	// it computed the selected folder itself or a path further down (#270).
	candidate := newPlace(path)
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
	for _, f := range stCfg.Folders() {
		if msg := candidate.overlapWith(f.Path); msg != "" {
			return msg
		}
	}

	// Reject a target directory that already holds content unless the caller
	// carries the user's explicit confirmation: syncing into it merges two
	// content sets and pushes the mix to every offering peer (#54). Same
	// hard-floor posture as the overlap check above — the client decides the
	// UX, this floor guarantees no caller can merge silently.
	if !allowNonEmpty {
		if msg := nonEmptyTargetError(path); msg != "" {
			return msg
		}
	}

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

	// A vault removed and accepted again is not held to its record from
	// before the removal (#329, decision 084).
	forgetEarlierIndexLocked(folderID)
	if err := commitConfigLocked(func(cfg *config.Configuration) {
		cfg.Folders = append(cfg.Folders, newFolder)
	}); err != nil {
		return fmt.Sprintf("modify config: %v", err)
	}
	noteFolderStorageLocked(newFolder)

	return ""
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
