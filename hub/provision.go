package main

import (
	"context"
	"crypto/rand"
	"encoding/hex"
	"errors"
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"strings"
	"syscall"
	"unicode"

	"github.com/psimaker/vaultsync/hub/join"
	"github.com/psimaker/vaultsync/hub/pairing"
)

// Provisioning is the only place the Hub changes Syncthing's configuration,
// and it does so under the same invariants the iOS app enforces on its side:
//
//   - two folders never overlap on disk (equal or nested paths);
//   - a folder is never created over a directory that already holds content
//     unless the operator explicitly adopts it (`vault adopt`);
//   - an existing folder's path is never changed, and nothing is ever deleted
//     but the empty directory a vault's creation made itself, when Syncthing
//     refused that vault in the same call (decision 099).
//
// New vaults always land under one fixed root (vaultsRoot/<dir>), which makes
// overlap with anything outside that root impossible by construction. The
// directory's name is made of ASCII letters, digits and hyphens only
// (vaultDir). Folder IDs are random and never derived from user input; the
// label carries the human name, and the iOS app maps a shared folder to
// <root>/<label>.

const (
	folderIDPrefix     = "vs-"
	maxVaultNameLength = pairing.MaxVaultName // characters (decision 089)
	// Hub folders keep every conflict copy and version: disk on a NAS is the
	// cheap resource, a user's lost edit is not.
	hubMaxConflicts     = -1
	hubRescanIntervalS  = 3600
	hubFSWatcherDelayS  = 10
	hubVersioningMaxAge = 30 * 24 * 60 * 60 // seconds; staggered versioning keeps 30 days
	hubVersioningClean  = 3600
)

var (
	errVaultNameEmpty   = errors.New("vault name is empty")
	errVaultNameTooLong = fmt.Errorf("vault name is longer than %d characters", maxVaultNameLength)
	errVaultNameInvalid = errors.New("vault name needs at least one letter or digit")
	errAdoptNoDirectory = errors.New("vault adopt takes the directory named after the vault in letters a to z and digits, and this name gives none")
	errVaultExists      = errors.New("a vault with this name already exists")
	errPathOverlap      = errors.New("path overlaps an existing vault")
	errPathNotEmpty     = errors.New("directory already holds files — adopt it explicitly with `vaultsync-hub vault adopt`")
)

// provisioner performs guarded configuration changes on the Hub's Syncthing.
type provisioner struct {
	client *SyncthingClient
	// vaultsRoot is the vaults directory as Syncthing sees it (goes into the
	// folder config).
	vaultsRoot string
	// localRoot is the same directory as this process sees it (used for
	// emptiness checks and mkdir). Identical in the shipped compose stack.
	localRoot string
	// dirState reports whether a directory exists and whether it is empty; a
	// package var so tests run without a filesystem.
	dirState func(path string) (exists, empty bool, err error)
	// mkdir makes a vault's directory and says whether this call made it
	// (mkdirVault); a package var so tests run without a filesystem.
	mkdir func(path string) (made bool, err error)
	// rmdir removes an empty directory and nothing else (syscall.Rmdir); a
	// package var so tests run without a filesystem.
	rmdir func(path string) error
	// isLink reports whether path itself is a symbolic link (os.Lstat); a
	// package var so tests run without a filesystem.
	isLink func(path string) (bool, error)
}

func newProvisioner(client *SyncthingClient, vaultsRoot, localRoot string) *provisioner {
	return &provisioner{
		client:     client,
		vaultsRoot: filepath.Clean(vaultsRoot),
		localRoot:  filepath.Clean(localRoot),
		dirState:   dirStateFS,
		mkdir:      mkdirVault,
		rmdir:      syscall.Rmdir,
		isLink:     isLinkFS,
	}
}

func isLinkFS(path string) (bool, error) {
	fi, err := os.Lstat(path)
	if err != nil {
		return false, err
	}
	return fi.Mode()&os.ModeSymlink != 0, nil
}

// mkdirVault makes a vault's directory: its parents as needed, then the
// directory itself with os.Mkdir, so that made says whether this call made
// it. A directory that is there already, made by someone else since the
// call looked, is no error and not made by this call; anything else at
// that place is an error.
func mkdirVault(path string) (made bool, err error) {
	if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
		return false, err
	}
	if err := os.Mkdir(path, 0o755); err != nil {
		if errors.Is(err, fs.ErrExist) {
			if fi, serr := os.Stat(path); serr == nil && fi.IsDir() {
				return false, nil
			}
		}
		return false, err
	}
	return true, nil
}

// dirStateFS is the shared emptiness rule (join.DirState): Syncthing's own
// marker and version store do not count as content.
func dirStateFS(path string) (bool, bool, error) { return join.DirState(path) }

// vaultInfo is what pairing and `status` report about one folder.
type vaultInfo = pairing.VaultInfo

// checkVaultName is the Hub's rule for a new vault's name, which
// `vaultsync-hub pair` checks too before it sends one: not empty, at most
// maxVaultNameLength characters, and at least one letter or digit, in any
// script (#438). A letter that shows nothing does not count: the four Hangul
// fillers (invisibleLetter), a short list, not a rule for every invisible
// character. Which directory the vault gets is vaultDir's.
func checkVaultName(name string) error {
	name = strings.TrimSpace(name)
	if name == "" {
		return errVaultNameEmpty
	}
	if len([]rune(name)) > maxVaultNameLength {
		return errVaultNameTooLong
	}
	for _, r := range name {
		if (unicode.IsLetter(r) && !invisibleLetter(r)) || unicode.IsDigit(r) {
			return nil
		}
	}
	return errVaultNameInvalid
}

// invisibleLetter reports the Hangul fillers, which Unicode counts as
// letters (Lo) but which draw nothing: a name of them alone was refused
// before #438 for having no slug, and a label of them would show blank.
func invisibleLetter(r rune) bool {
	switch r {
	case 0x115F, 0x1160, 0x3164, 0xFFA0:
		return true
	}
	return false
}

// slugify maps a human vault name onto a safe directory name: ASCII letters
// and digits, lower case, dashes between words. Everything else — including
// path separators, dots and unicode punctuation — is dropped, so a name can
// never escape vaultsRoot. A name with nothing left has no slug: "".
func slugify(name string) string {
	name = strings.TrimSpace(name)
	var b strings.Builder
	lastDash := true
	for _, r := range strings.ToLower(name) {
		switch {
		case r >= 'a' && r <= 'z', r >= '0' && r <= '9':
			b.WriteRune(r)
			lastDash = false
		case unicode.IsSpace(r), r == '-', r == '_', r == '.':
			if !lastDash {
				b.WriteByte('-')
				lastDash = true
			}
		default:
			// Fold the most common umlauts so "Notizen für Ärzte" stays readable.
			switch r {
			case 'ä':
				b.WriteString("ae")
			case 'ö':
				b.WriteString("oe")
			case 'ü':
				b.WriteString("ue")
			case 'ß':
				b.WriteString("ss")
			default:
				continue
			}
			lastDash = false
		}
	}
	return strings.Trim(b.String(), "-")
}

// vaultDir names a new vault's directory under the vaults root (decision
// 099): the slug where the name has one and no configured folder's path
// overlaps it; a taken slug followed by a hyphen and the first six
// characters of the folder ID's random part (work-2024-3fa91c beside
// work-2024); and the folder ID where that is taken too or the name has no
// slug (笔记). The name's own letters never go into it: a directory named in
// them could hide, normalise or fold differently on each file system.
// Whatever comes out still passes the overlap check in createVault.
func vaultDir(slug, folderID string, taken func(dir string) bool) string {
	if slug != "" {
		if !taken(slug) {
			return slug
		}
		if random := strings.TrimPrefix(folderID, folderIDPrefix); len(random) >= 6 {
			if dir := slug + "-" + random[:6]; !taken(dir) {
				return dir
			}
		}
	}
	return folderID
}

// pathsOverlap reports whether two cleaned paths are equal or nested — the same
// rule as the iOS app's folderPathOverlapError (decision 001), shared with the
// device side as join.PathsOverlap.
func pathsOverlap(a, b string) bool { return join.PathsOverlap(a, b) }

func newFolderID() (string, error) {
	var b [6]byte
	if _, err := rand.Read(b[:]); err != nil {
		return "", err
	}
	return folderIDPrefix + hex.EncodeToString(b[:]), nil
}

// unknownFiles is what a vault reports while the Hub does not know what it
// holds. The desktop agent and `vaultsync-hub pair` fail closed on it — a
// folder that holds files is never combined with such a vault — and the
// CLIs show no number; the iPhone shows a count only when it is positive.
const unknownFiles int64 = -1

// vaultFiles reports what a vault holds, or unknownFiles (#214). A positive
// count is what Syncthing's index knows locally or globally — files on the
// Hub, or announced by another device and not downloaded yet — and is safe
// either way: a device never combines its files with them. Zero is the one
// count that lets a device make its files the vault's first copy, so it is
// proven, not assumed: the index knows of no file, directory or link
// anywhere; the vault's directory, reached without a link, is empty on
// disk right now (the index lags a copy made on the Hub itself by a scan);
// and the folder is running — paused and stopped folders answer with empty
// counters. An observation at that instant, not a reservation: what arrives
// after the device's last look is the residual #206 closes. Decision 047.
func (p *provisioner) vaultFiles(ctx context.Context, f folderConfig) int64 {
	st, err := p.client.DBStatus(ctx, f.ID)
	if err != nil {
		return unknownFiles
	}
	if n := max(st.LocalFiles, st.GlobalFiles); n > 0 {
		return n
	}
	// No file anywhere — but directories and links, here or announced, are
	// content too, and a count of files cannot say so.
	if max(st.LocalDirectories, st.GlobalDirectories, st.LocalSymlinks, st.GlobalSymlinks) > 0 {
		return unknownFiles
	}
	local, ok := p.localPath(f.Path)
	if !ok {
		return unknownFiles
	}
	// A link below the vaults root may lead Syncthing one way and this
	// process another when the two mount the root differently (localRoot,
	// vaultsRoot): what is looked at must be the directory itself.
	if linked, err := p.reachedThroughLink(local); err != nil || linked {
		return unknownFiles
	}
	exists, empty, err := p.dirState(local)
	if err != nil || !exists || !empty {
		return unknownFiles
	}
	switch st.State {
	case "idle", "scanning", "scan-waiting":
		return 0
	}
	return unknownFiles
}

// localPath is a vault's directory as this process sees it: the vaults root
// is one directory, mounted at vaultsRoot for Syncthing and at localRoot
// here. A folder elsewhere cannot be looked at.
func (p *provisioner) localPath(syncthingPath string) (string, bool) {
	rel, err := filepath.Rel(p.vaultsRoot, filepath.Clean(syncthingPath))
	if err != nil || rel == ".." || strings.HasPrefix(rel, ".."+string(filepath.Separator)) {
		return "", false
	}
	return filepath.Join(p.localRoot, rel), true
}

// reachedThroughLink: whether any path component between the local vaults
// root (exclusive) and local (inclusive) is a symbolic link.
func (p *provisioner) reachedThroughLink(local string) (bool, error) {
	rel, err := filepath.Rel(p.localRoot, local)
	if err != nil {
		return false, err
	}
	at := p.localRoot
	for _, part := range strings.Split(rel, string(filepath.Separator)) {
		if part == "." || part == "" {
			continue
		}
		at = filepath.Join(at, part)
		linked, err := p.isLink(at)
		if err != nil || linked {
			return linked, err
		}
	}
	return false, nil
}

// listVaults returns every configured folder with its file count (or
// unknownFiles) and peers.
func (p *provisioner) listVaults(ctx context.Context) ([]vaultInfo, error) {
	folders, err := p.client.Folders(ctx)
	if err != nil {
		return nil, err
	}
	myID, err := p.client.MyID(ctx)
	if err != nil {
		return nil, err
	}
	out := make([]vaultInfo, 0, len(folders))
	for _, f := range folders {
		info := vaultInfo{ID: f.ID, Label: f.Label, Files: p.vaultFiles(ctx, f)}
		if info.Label == "" {
			info.Label = f.ID
		}
		for _, d := range f.Devices {
			if d.DeviceID != myID {
				info.SharedWith = append(info.SharedWith, d.DeviceID)
			}
		}
		out = append(out, info)
	}
	return out, nil
}

// findVaultByLabel returns the folder whose label (or id) matches name,
// case-insensitively, or nil.
func findVaultByLabel(folders []folderConfig, name string) *folderConfig {
	name = strings.TrimSpace(name)
	for i := range folders {
		if strings.EqualFold(folders[i].Label, name) || folders[i].ID == name {
			return &folders[i]
		}
	}
	return nil
}

// createVault adds a new folder under vaultsRoot, in the directory vaultDir
// names. adopt allows an existing non-empty directory at the computed path
// to become the vault (operator consent, CLI only — never reachable from the
// pairing endpoint); it takes only the directory named by the slug, never
// another one, so an adopted vault is always the directory its operator put
// there.
func (p *provisioner) createVault(ctx context.Context, name string, adopt bool) (folderConfig, error) {
	if err := checkVaultName(name); err != nil {
		return folderConfig{}, err
	}
	slug := slugify(name)
	folders, err := p.client.Folders(ctx)
	if err != nil {
		return folderConfig{}, err
	}
	if findVaultByLabel(folders, name) != nil {
		return folderConfig{}, errVaultExists
	}
	if adopt && slug == "" {
		return folderConfig{}, errAdoptNoDirectory
	}
	myID, err := p.client.MyID(ctx)
	if err != nil {
		return folderConfig{}, err
	}
	id, err := newFolderID()
	if err != nil {
		return folderConfig{}, err
	}
	dir := slug
	if !adopt {
		// Taken is a configured folder's path only. A directory that holds
		// files but is no vault is not taken: it stays refused below, with
		// the way to adopt it, because only its operator knows whose it is.
		dir = vaultDir(slug, id, func(d string) bool {
			at := filepath.Join(p.vaultsRoot, d)
			for _, f := range folders {
				if pathsOverlap(f.Path, at) {
					return true
				}
			}
			return false
		})
	}
	syncthingPath := filepath.Join(p.vaultsRoot, dir)
	localPath := filepath.Join(p.localRoot, dir)
	for _, f := range folders {
		if pathsOverlap(f.Path, syncthingPath) {
			return folderConfig{}, fmt.Errorf("%w (%s)", errPathOverlap, f.Label)
		}
	}
	exists, empty, err := p.dirState(localPath)
	if err != nil {
		return folderConfig{}, err
	}
	if exists && !empty && !adopt {
		return folderConfig{}, errPathNotEmpty
	}
	made := false
	if !exists {
		if made, err = p.mkdir(localPath); err != nil {
			return folderConfig{}, fmt.Errorf("create vault directory: %w", err)
		}
	}
	f := folderConfig{
		ID:               id,
		Label:            strings.TrimSpace(name),
		Path:             syncthingPath,
		Type:             "sendreceive",
		Devices:          []folderDevice{{DeviceID: myID}},
		RescanIntervalS:  hubRescanIntervalS,
		FSWatcherEnabled: true,
		FSWatcherDelayS:  hubFSWatcherDelayS,
		IgnorePerms:      true,
		AutoNormalize:    true,
		MaxConflicts:     hubMaxConflicts,
		Versioning:       hubVersioning(),
	}
	if err := p.client.AddFolder(ctx, f); err != nil {
		// A directory named after the folder ID is new on every attempt, so
		// one left behind by each failure would pile up. It goes only when
		// this call made it, Syncthing's folder list read again holds no
		// folder with the new ID, and it is empty (rmdir refuses anything
		// else). The failure alone proves nothing: Syncthing answers 500
		// when saving its configuration fails after it took the folder, and
		// a lost answer says nothing at all. A failed read keeps it.
		if made {
			if after, rerr := p.client.Folders(ctx); rerr == nil && !hasFolderID(after, id) {
				_ = p.rmdir(localPath)
			}
		}
		return folderConfig{}, err
	}
	return f, nil
}

// hasFolderID reports whether folders holds a folder with this ID.
func hasFolderID(folders []folderConfig, id string) bool {
	for _, f := range folders {
		if f.ID == id {
			return true
		}
	}
	return false
}

func hubVersioning() versioningConfig {
	return versioningConfig{
		Type: "staggered",
		Params: map[string]string{
			"maxAge":        fmt.Sprint(hubVersioningMaxAge),
			"cleanInterval": fmt.Sprint(hubVersioningClean),
		},
		CleanupIntervalS: hubVersioningClean,
		FSType:           "basic",
	}
}

// ensureDevice adds the device to Syncthing if it is unknown. An existing
// entry is left untouched except for filling in an empty name
// (join.EnsureDevice, which the device side uses for the Hub).
func (p *provisioner) ensureDevice(ctx context.Context, deviceID, name string) error {
	return join.EnsureDevice(ctx, p.client, deviceID, name)
}

// shareVault adds deviceID to the folder's device list. Idempotent; the
// folder's path and every other setting stay exactly as they are — the update
// is a read-modify-write of the raw folder object (see FolderRaw for why a
// PATCH would corrupt hub defaults).
func (p *provisioner) shareVault(ctx context.Context, folderID, deviceID string) error {
	raw, err := p.client.FolderRaw(ctx, folderID)
	if err != nil {
		var apiErr *apiError
		if errors.As(err, &apiErr) && apiErr.Status == 404 {
			return fmt.Errorf("vault %s not found", folderID)
		}
		return err
	}
	devices, _ := raw["devices"].([]any)
	for _, d := range devices {
		if m, ok := d.(map[string]any); ok && m["deviceID"] == deviceID {
			return nil
		}
	}
	raw["devices"] = append(devices, map[string]any{"deviceID": deviceID})
	if path, _ := raw["path"].(string); path == "" {
		return fmt.Errorf("vault %s has no path; refusing to rewrite it", folderID)
	}
	return p.client.PutFolderRaw(ctx, folderID, raw)
}
