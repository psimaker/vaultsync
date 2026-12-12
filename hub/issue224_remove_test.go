package main

import (
	"bytes"
	"context"
	"errors"
	"io"
	"os"
	"path/filepath"
	"reflect"
	"sort"
	"strings"
	"testing"
	"time"
	"unicode"
)

// #224, decision 094: `vaultsync-hub device remove` takes a device the Hub no
// longer needs off the Hub's Syncthing and out of its state file, in that
// order, after the operator's word, and sends no folder object.

const (
	idOldHermes = fakeDeviceID      // BBBBBBB: the identity a wiped computer left behind
	idNewHermes = fakeOtherDeviceID // CCCCCCC: the same computer, set up again; connected
)

var idLaptop = testDeviceID("DDDDDDD")

type removeFixture struct {
	fake   *fakeSyncthing
	client *SyncthingClient
	store  *stateStore
	out    *bytes.Buffer
	seen   time.Time
	url    string
	close  func()
}

// newRemoveFixture is a Hub with the old and the new "hermes" and a laptop.
// Notes is shared with both hermes, Old Notes only with the old one, Work
// with the laptop.
func newRemoveFixture(t *testing.T) *removeFixture {
	t.Helper()
	fake, srv := newFakeSyncthing(t, fakeHubID)
	fake.devices = append(fake.devices,
		deviceConfig{DeviceID: idOldHermes, Name: "hermes"},
		deviceConfig{DeviceID: idNewHermes, Name: "hermes"},
		deviceConfig{DeviceID: idLaptop, Name: "laptop"},
	)
	fake.connected[idNewHermes] = true
	seen := time.Date(2026, 10, 7, 14, 2, 0, 0, time.UTC)
	fake.lastSeen[idOldHermes] = seen
	fake.folders = []folderConfig{
		{ID: "vs-000000000001", Label: "Notes", Path: "/var/syncthing/vaults/notes", MaxConflicts: -1,
			Devices: []folderDevice{{DeviceID: fakeHubID}, {DeviceID: idOldHermes}, {DeviceID: idNewHermes}}},
		{ID: "vs-000000000002", Label: "Old Notes", Path: "/var/syncthing/vaults/old-notes", MaxConflicts: -1,
			Devices: []folderDevice{{DeviceID: fakeHubID}, {DeviceID: idOldHermes}}},
		{ID: "vs-000000000003", Label: "Work", Path: "/var/syncthing/vaults/work", MaxConflicts: -1,
			Devices: []folderDevice{{DeviceID: fakeHubID}, {DeviceID: idLaptop}}},
	}
	store := newStateStore(filepath.Join(t.TempDir(), "state.json"))
	if _, err := store.update(func(st *hubState) error {
		for _, d := range []struct{ id, name, vault string }{
			{idOldHermes, "hermes", "Notes"}, {idNewHermes, "hermes", "Notes"}, {idLaptop, "laptop", "Work"},
		} {
			st.recordDevice(pairedDevice{DeviceID: d.id, Name: d.name, PairedAt: seen, Vaults: []string{d.vault}})
		}
		return nil
	}); err != nil {
		t.Fatal(err)
	}
	return &removeFixture{fake: fake, client: fake.client(srv), store: store, out: &bytes.Buffer{}, seen: seen, url: srv.URL, close: srv.Close}
}

// options answers the question with typed; nil typed means no terminal.
func (fx *removeFixture) options(confirm string, typed *string) removeOptions {
	return removeOptions{
		out:     fx.out,
		confirm: confirm,
		terminal: func() (io.ReadCloser, error) {
			if typed == nil {
				return nil, errors.New("no terminal")
			}
			return io.NopCloser(strings.NewReader(*typed)), nil
		},
		forget: fx.store.forgetDevice,
		records: func() ([]pairedDevice, error) {
			st, err := fx.store.load()
			if err != nil {
				return nil, err
			}
			return st.Devices, nil
		},
	}
}

func typed(s string) *string { return &s }

func (fx *removeFixture) deviceIDs() []string {
	fx.fake.mu.Lock()
	defer fx.fake.mu.Unlock()
	var ids []string
	for _, d := range fx.fake.devices {
		ids = append(ids, d.DeviceID)
	}
	sort.Strings(ids)
	return ids
}

func (fx *removeFixture) recordIDs(t *testing.T) []string {
	t.Helper()
	st, err := fx.store.load()
	if err != nil {
		t.Fatal(err)
	}
	var ids []string
	for _, d := range st.Devices {
		ids = append(ids, d.DeviceID)
	}
	sort.Strings(ids)
	return ids
}

func (fx *removeFixture) folderDeviceIDs(label string) []string {
	f := fx.fake.folderByLabel(label)
	var ids []string
	for _, d := range f.Devices {
		ids = append(ids, d.DeviceID)
	}
	sort.Strings(ids)
	return ids
}

// nothingRemoved checks that a refusal changed nothing and said so.
func (fx *removeFixture) nothingRemoved(t *testing.T, err error) {
	t.Helper()
	if err == nil || !strings.HasSuffix(err.Error(), "Nothing was removed") {
		t.Fatalf("want a refusal ending in \"Nothing was removed\", got %v", err)
	}
	if len(fx.fake.deviceDeletes) != 0 || fx.fake.folderWrites != 0 {
		t.Fatalf("a refusal sent %d removals and %d folder writes", len(fx.fake.deviceDeletes), fx.fake.folderWrites)
	}
	if got, want := fx.deviceIDs(), sortedIDs(fakeHubID, idOldHermes, idNewHermes, idLaptop); !reflect.DeepEqual(got, want) {
		t.Fatalf("devices after a refusal: %v", got)
	}
	if got, want := fx.recordIDs(t), sortedIDs(idOldHermes, idNewHermes, idLaptop); !reflect.DeepEqual(got, want) {
		t.Fatalf("records after a refusal: %v", got)
	}
}

func TestIssue224_RemoveTakesTheDeviceOffTheHubAndOutOfEveryVault(t *testing.T) {
	fx := newRemoveFixture(t)
	if err := removeDevice(context.Background(), fx.client, "BBBBBBB", fx.options("", typed("bbbbbbb\n"))); err != nil {
		t.Fatalf("remove: %v\n%s", err, fx.out)
	}
	if got := fx.fake.deviceDeletes; !reflect.DeepEqual(got, []string{idOldHermes}) {
		t.Fatalf("removals sent: %v", got)
	}
	if fx.fake.folderWrites != 0 {
		t.Fatalf("%d folder objects were sent; the engine's DELETE alone takes the device out of its vaults", fx.fake.folderWrites)
	}
	if got, want := fx.deviceIDs(), sortedIDs(fakeHubID, idNewHermes, idLaptop); !reflect.DeepEqual(got, want) {
		t.Fatalf("devices: %v", got)
	}
	if got, want := fx.folderDeviceIDs("Notes"), sortedIDs(fakeHubID, idNewHermes); !reflect.DeepEqual(got, want) {
		t.Fatalf("Notes is shared with %v", got)
	}
	if got := fx.folderDeviceIDs("Old Notes"); !reflect.DeepEqual(got, []string{fakeHubID}) {
		t.Fatalf("Old Notes is shared with %v", got)
	}
	if f := fx.fake.folderByLabel("Old Notes"); f == nil || f.Path != "/var/syncthing/vaults/old-notes" || f.MaxConflicts != -1 {
		t.Fatalf("Old Notes changed: %+v", f)
	}
	if got, want := fx.recordIDs(t), sortedIDs(idNewHermes, idLaptop); !reflect.DeepEqual(got, want) {
		t.Fatalf("records: %v", got)
	}
	out := fx.out.String()
	for _, want := range []string{
		"Device BBBBBBB (hermes)\n",
		"  Device ID:  " + idOldHermes + "\n",
		"  Last seen:  " + fx.seen.Local().Format("2006-01-02 15:04 MST") + "\n",
		"  Vaults:     Notes, Old Notes\n",
		"  Old Notes is then shared with no device. It stays on the Hub with all its files.\n",
		"No file is touched, on the Hub or on the device.\n",
		"It will not sync with this Hub again by itself. With a new pairing code it can\npair again, and then it gets only the vaults that pairing names.\n",
		"  - in the Hub's Syncthing Web UI: add the device, then share its vaults with it\n    again;\n",
		"  - on an iPhone: remove the vault in VaultSync (its files stay), then add the\n    Hub with a new code;\n",
		"and copy notes written in the old folder\n    meanwhile over by hand;\n",
		"  - on a computer that runs its own Syncthing: vaultsync-hub pair with a new\n    code and --vault for each vault.\n",
		"deleted on it is then deleted on the Hub too.\n",
		"Type BBBBBBB to remove it; anything else keeps it: ",
		"✓ BBBBBBB (hermes) is removed from the Hub and from Notes, Old Notes.\n",
	} {
		if !strings.Contains(out, want) {
			t.Errorf("the output lacks %q:\n%s", want, out)
		}
	}
	if warn, ask := strings.Index(out, "It will not sync with this Hub again by itself"), strings.Index(out, "Type BBBBBBB"); warn < 0 || ask < 0 || warn > ask {
		t.Errorf("the device's way back is not said before the question:\n%s", out)
	}
	if strings.Contains(out, "decision") || strings.Contains(out, "does\nnot bring it back") {
		t.Errorf("the operator is sent to a decision record, or told pairing never brings it back:\n%s", out)
	}
	if strings.Contains(out, "Notes is then shared with no device") && !strings.Contains(out, "Old Notes is then") {
		t.Errorf("Notes keeps the new hermes:\n%s", out)
	}
}

// A vault's name comes from the device that made it, and the confirmation
// is what the operator decides a removal on: each name is cleaned as
// `status` cleans it (decision 061), and one that cleans to nothing shows
// the vault's ID.
func TestIssue224_RemoveCleansAVaultsNameLikeStatus(t *testing.T) {
	fx := newRemoveFixture(t)
	names := []struct{ id, label, shown string }{
		{"vs-000000000004", "two\u2028lines", "twolines"},
		{"vs-000000000005", "\u202Eesrever", "esrever"},
		{"vs-000000000006", "clear\x1b[2J\nNo file is touched", "clear[2JNo file is touched"},
		{"vs-000000000007", "\u200b", "vs-000000000007"},
	}
	shown := []string{"Notes", "Old Notes"}
	for _, n := range names {
		fx.fake.folders = append(fx.fake.folders, folderConfig{ID: n.id, Label: n.label, Path: "/var/syncthing/vaults/" + n.id,
			Devices: []folderDevice{{DeviceID: fakeHubID}, {DeviceID: idOldHermes}}})
		shown = append(shown, n.shown)
	}
	if err := removeDevice(context.Background(), fx.client, "BBBBBBB", fx.options("", typed("bbbbbbb\n"))); err != nil {
		t.Fatalf("remove: %v\n%s", err, fx.out)
	}
	out := fx.out.String()
	wants := []string{
		"  Vaults:     " + strings.Join(shown, ", ") + "\n",
		"✓ BBBBBBB (hermes) is removed from the Hub and from " + strings.Join(shown, ", ") + ".\n",
	}
	for _, n := range names {
		wants = append(wants, "  "+n.shown+" is then shared with no device. It stays on the Hub with all its files.\n")
	}
	for _, want := range wants {
		if !strings.Contains(out, want) {
			t.Errorf("the output lacks %q:\n%s", want, out)
		}
	}
	for _, r := range out {
		if r != '\n' && unicode.In(r, unicode.Cc, unicode.Cf, unicode.Zl, unicode.Zp) {
			t.Errorf("device remove printed U+%04X", r)
		}
	}
	if got := strings.Count(out, "\nNo file is touched"); got != 1 {
		t.Errorf("a vault's name made a line of the confirmation: %d lines start \"No file is touched\"\n%s", got, out)
	}
}

func TestIssue224_RemoveAsksForTheShortIDAndNothingElse(t *testing.T) {
	for _, answer := range []string{"", "\n", "yes\n", "y\n", "hermes\n", idOldHermes + "\n", "CCCCCCC\n", "BBBBBB\n"} {
		t.Run(strings.TrimSpace(answer), func(t *testing.T) {
			fx := newRemoveFixture(t)
			err := removeDevice(context.Background(), fx.client, "BBBBBBB", fx.options("", typed(answer)))
			fx.nothingRemoved(t, err)
			if !strings.Contains(err.Error(), "BBBBBBB was not typed") {
				t.Errorf("refusal: %v", err)
			}
		})
	}
}

func TestIssue224_RemoveWithoutATerminalTakesOnlyTheFullIDAsConfirm(t *testing.T) {
	fx := newRemoveFixture(t)
	err := removeDevice(context.Background(), fx.client, "BBBBBBB", fx.options("", nil))
	fx.nothingRemoved(t, err)
	if !strings.Contains(err.Error(), "there is no terminal to ask on") || !strings.Contains(err.Error(), "--confirm") {
		t.Errorf("refusal without a terminal: %v", err)
	}
	if !strings.Contains(fx.out.String(), "  Device ID:  "+idOldHermes) {
		t.Errorf("the full ID to confirm with is not shown:\n%s", fx.out)
	}
	for _, confirm := range []string{"BBBBBBB", idLaptop, "yes", idOldHermes + "X"} {
		err := removeDevice(context.Background(), fx.client, "BBBBBBB", fx.options(confirm, nil))
		fx.nothingRemoved(t, err)
		if !strings.Contains(err.Error(), "--confirm names") {
			t.Errorf("--confirm %s: %v", confirm, err)
		}
	}
	// --confirm decides on a terminal too, whatever is typed there.
	if err := removeDevice(context.Background(), fx.client, "BBBBBBB", fx.options(strings.ToLower(idOldHermes), typed("no\n"))); err != nil {
		t.Fatalf("--confirm with the full ID: %v", err)
	}
	if got := fx.fake.deviceDeletes; !reflect.DeepEqual(got, []string{idOldHermes}) {
		t.Fatalf("removals sent: %v", got)
	}
}

func TestIssue224_RemoveRefusesAConnectedDevice(t *testing.T) {
	fx := newRemoveFixture(t)
	err := removeDevice(context.Background(), fx.client, "CCCCCCC", fx.options(idNewHermes, nil))
	fx.nothingRemoved(t, err)
	if !strings.Contains(err.Error(), "CCCCCCC (hermes) is connected right now") || !strings.Contains(err.Error(), "Web UI") {
		t.Errorf("refusal: %v", err)
	}

	// A device that connects while the question waits stays too.
	fx = newRemoveFixture(t)
	o := fx.options("", nil)
	o.terminal = func() (io.ReadCloser, error) {
		fx.fake.mu.Lock()
		fx.fake.connected[idOldHermes] = true
		fx.fake.mu.Unlock()
		return io.NopCloser(strings.NewReader("BBBBBBB\n")), nil
	}
	err = removeDevice(context.Background(), fx.client, "BBBBBBB", o)
	fx.nothingRemoved(t, err)
	if !strings.Contains(err.Error(), "BBBBBBB (hermes) is connected right now") {
		t.Errorf("refusal after the question: %v", err)
	}
}

func TestIssue224_RemoveRefusesTheHubItself(t *testing.T) {
	for _, arg := range []string{"AAAAAAA", fakeHubID} {
		fx := newRemoveFixture(t)
		err := removeDevice(context.Background(), fx.client, arg, fx.options(fakeHubID, typed("AAAAAAA\n")))
		fx.nothingRemoved(t, err)
		if !strings.Contains(err.Error(), "is this Hub itself") {
			t.Errorf("%s: %v", arg, err)
		}
	}
}

func TestIssue224_RemoveRefusesWhileAnIntroducerCouldAddItBack(t *testing.T) {
	fx := newRemoveFixture(t)
	fx.fake.devices[3].Introducer = true // the laptop
	err := removeDevice(context.Background(), fx.client, "BBBBBBB", fx.options(idOldHermes, nil))
	fx.nothingRemoved(t, err)
	if !strings.Contains(err.Error(), "DDDDDDD (laptop) is marked as an introducer") || !strings.Contains(err.Error(), "Web UI") {
		t.Errorf("refusal: %v", err)
	}
}

func TestIssue224_RemoveNamesADeviceByItsIDOnly(t *testing.T) {
	cases := []struct{ arg, says string }{
		{"hermes", `"hermes" is not a device ID`},
		{"", `"" is not a device ID`},
		{"BBBBBBB-BBBBBBB", "is not a device ID"},
		{"ZZZZZZZ", "no device of this Hub has the short ID ZZZZZZZ"},
		{testDeviceID("ZZZZZZZ"), "no device of this Hub has the ID " + testDeviceID("ZZZZZZZ")},
	}
	for _, c := range cases {
		fx := newRemoveFixture(t)
		err := removeDevice(context.Background(), fx.client, c.arg, fx.options(idOldHermes, typed("BBBBBBB\n")))
		fx.nothingRemoved(t, err)
		if !strings.Contains(err.Error(), c.says) {
			t.Errorf("%q: %v", c.arg, err)
		}
	}

	// Two devices whose IDs share their first group: the short ID names neither.
	fx := newRemoveFixture(t)
	twin := "BBBBBBB-CCCCCCC-CCCCCCC-CCCCCCC-CCCCCCC-CCCCCCC-CCCCCCC-CCCCCCC"
	fx.fake.devices = append(fx.fake.devices, deviceConfig{DeviceID: twin, Name: "twin"})
	err := removeDevice(context.Background(), fx.client, "bbbbbbb", fx.options("", typed("BBBBBBB\n")))
	if err == nil || !strings.Contains(err.Error(), "matches 2 devices") || len(fx.fake.deviceDeletes) != 0 {
		t.Fatalf("an ambiguous short ID: %v, removals %v", err, fx.fake.deviceDeletes)
	}
}

// The engine's change first, the state file's second; a second run finishes
// what a failed second write left (decision 094 (2)).
func TestIssue224_RemoveWritesTheEngineFirstAndTheRecordSecond(t *testing.T) {
	fx := newRemoveFixture(t)
	o := fx.options(idOldHermes, nil)
	o.forget = func(string) (*pairedDevice, error) { return nil, errors.New("read-only file system") }
	err := removeDevice(context.Background(), fx.client, "BBBBBBB", o)
	if err == nil || !strings.Contains(err.Error(), "BBBBBBB (hermes) is removed from the Hub's Syncthing and from its vaults, but its record in the Hub's state file could not be dropped (read-only file system)") ||
		!strings.Contains(err.Error(), "Run `vaultsync-hub device remove "+idOldHermes+"` again") {
		t.Fatalf("a failed second write: %v", err)
	}
	if got, want := fx.deviceIDs(), sortedIDs(fakeHubID, idNewHermes, idLaptop); !reflect.DeepEqual(got, want) {
		t.Fatalf("the engine's change did not come first: %v", got)
	}
	if got, want := fx.recordIDs(t), sortedIDs(idOldHermes, idNewHermes, idLaptop); !reflect.DeepEqual(got, want) {
		t.Fatalf("records: %v", got)
	}

	// The short ID now names no device; it points to the full one and drops nothing.
	fx.out.Reset()
	err = removeDevice(context.Background(), fx.client, "BBBBBBB", fx.options("", typed("BBBBBBB\n")))
	if err == nil || !strings.Contains(err.Error(), "still records "+idOldHermes+" (hermes)") || !strings.HasSuffix(err.Error(), "Nothing was removed") {
		t.Fatalf("the short ID of a leftover record: %v", err)
	}
	if got := fx.recordIDs(t); len(got) != 3 {
		t.Fatalf("records: %v", got)
	}

	// The full ID drops the record, without the question, and says so.
	fx.out.Reset()
	if err := removeDevice(context.Background(), fx.client, idOldHermes, fx.options("", nil)); err != nil {
		t.Fatalf("second run: %v", err)
	}
	if want := "The Hub's Syncthing has no device " + idOldHermes + ". Its record in the Hub's state file (hermes, paired " + fx.seen.Local().Format("2006-01-02") + ") is dropped now.\n"; fx.out.String() != want {
		t.Fatalf("second run said:\n%s\nwant:\n%s", fx.out, want)
	}
	if got, want := fx.recordIDs(t), sortedIDs(idNewHermes, idLaptop); !reflect.DeepEqual(got, want) {
		t.Fatalf("records after the second run: %v", got)
	}
	if len(fx.fake.deviceDeletes) != 1 || fx.fake.folderWrites != 0 {
		t.Fatalf("the second run sent %v and %d folder writes", fx.fake.deviceDeletes, fx.fake.folderWrites)
	}

	// A third run finds nothing.
	err = removeDevice(context.Background(), fx.client, idOldHermes, fx.options("", nil))
	if err == nil || !strings.Contains(err.Error(), "no device of this Hub has the ID "+idOldHermes) || !strings.HasSuffix(err.Error(), "Nothing was removed") {
		t.Fatalf("third run: %v", err)
	}
}

// A pairing's record is written before the device is registered or its vault
// made, and says what the device asked for (decision 097): it can name a
// vault that was never made, or never shared with the device, and a device
// the Hub's Syncthing never had. A removal shows and removes what the Hub's
// Syncthing has, never what the record names.
func TestIssue224_RemoveGoesByWhatTheHubsSyncthingHasNotByTheRecord(t *testing.T) {
	fx := newRemoveFixture(t)
	tablet := testDeviceID("EEEEEEE")
	if _, err := fx.store.update(func(st *hubState) error {
		for i := range st.Devices {
			if st.Devices[i].DeviceID == idLaptop {
				// Diary was never made; Old Notes was never shared with the laptop.
				st.Devices[i].Vaults = []string{"Diary", "Old Notes", "Work"}
			}
		}
		// A pairing recorded, then refused at its registration.
		st.recordDevice(pairedDevice{DeviceID: tablet, Name: "tablet", PairedAt: fx.seen, Vaults: []string{"Notes"}})
		return nil
	}); err != nil {
		t.Fatal(err)
	}
	if err := removeDevice(context.Background(), fx.client, "DDDDDDD", fx.options("", typed("DDDDDDD\n"))); err != nil {
		t.Fatalf("remove: %v\n%s", err, fx.out)
	}
	out := fx.out.String()
	for _, want := range []string{
		"  Vaults:     Work\n",
		"  Work is then shared with no device. It stays on the Hub with all its files.\n",
		"✓ DDDDDDD (laptop) is removed from the Hub and from Work.\n",
	} {
		if !strings.Contains(out, want) {
			t.Errorf("the output lacks %q:\n%s", want, out)
		}
	}
	if strings.Contains(out, "Diary") || strings.Contains(out, "Old Notes") {
		t.Errorf("the removal shows vaults only the record names:\n%s", out)
	}
	if got := fx.fake.deviceDeletes; !reflect.DeepEqual(got, []string{idLaptop}) || fx.fake.folderWrites != 0 {
		t.Fatalf("sent removals %v and %d folder writes", got, fx.fake.folderWrites)
	}
	if fx.fake.folderByLabel("Diary") != nil {
		t.Fatal("a vault only the record names was made")
	}
	if got := fx.folderDeviceIDs("Old Notes"); !reflect.DeepEqual(got, sortedIDs(fakeHubID, idOldHermes)) {
		t.Fatalf("Old Notes is shared with %v", got)
	}
	if got, want := fx.recordIDs(t), sortedIDs(idOldHermes, idNewHermes, tablet); !reflect.DeepEqual(got, want) {
		t.Fatalf("records: %v", got)
	}

	// The device the Hub's Syncthing never had: its full ID drops the record
	// alone, and the words do not say it was there before.
	fx.out.Reset()
	if err := removeDevice(context.Background(), fx.client, tablet, fx.options("", nil)); err != nil {
		t.Fatalf("the never registered device: %v", err)
	}
	if want := "The Hub's Syncthing has no device " + tablet + ". Its record in the Hub's state file (tablet, paired " + fx.seen.Local().Format("2006-01-02") + ") is dropped now.\n"; fx.out.String() != want {
		t.Fatalf("it said:\n%s\nwant:\n%s", fx.out, want)
	}
	if len(fx.fake.deviceDeletes) != 1 || fx.fake.folderWrites != 0 {
		t.Fatalf("it sent %v and %d folder writes", fx.fake.deviceDeletes, fx.fake.folderWrites)
	}
	if got, want := fx.recordIDs(t), sortedIDs(idOldHermes, idNewHermes); !reflect.DeepEqual(got, want) {
		t.Fatalf("records: %v", got)
	}
	if got := fx.folderDeviceIDs("Notes"); !reflect.DeepEqual(got, sortedIDs(fakeHubID, idOldHermes, idNewHermes)) {
		t.Fatalf("Notes is shared with %v", got)
	}
}

func TestIssue224_RemoveWithTheEngineFailingRemovesNothing(t *testing.T) {
	// The engine refuses the change: the record stays for a later run.
	fx := newRemoveFixture(t)
	fx.fake.failDeviceDel = true
	err := removeDevice(context.Background(), fx.client, "BBBBBBB", fx.options(idOldHermes, nil))
	if err == nil || !strings.Contains(err.Error(), "answered the removal of BBBBBBB (hermes) with an error") {
		t.Fatalf("a failed removal: %v", err)
	}
	if got, want := fx.recordIDs(t), sortedIDs(idOldHermes, idNewHermes, idLaptop); !reflect.DeepEqual(got, want) {
		t.Fatalf("records after a failed removal: %v", got)
	}

	// The engine does not answer: nothing is removed, a leftover record neither.
	fx = newRemoveFixture(t)
	fx.close()
	for _, arg := range []string{"BBBBBBB", idOldHermes} {
		err := removeDevice(context.Background(), fx.client, arg, fx.options(idOldHermes, nil))
		if err == nil || !strings.Contains(err.Error(), "the Hub's Syncthing did not answer") || !strings.HasSuffix(err.Error(), "Nothing was removed") {
			t.Fatalf("%s with no engine: %v", arg, err)
		}
	}
	if got, want := fx.recordIDs(t), sortedIDs(idOldHermes, idNewHermes, idLaptop); !reflect.DeepEqual(got, want) {
		t.Fatalf("records with no engine: %v", got)
	}
}

func TestIssue224_DeviceRemoveTakesTheIDBeforeOrAfterConfirm(t *testing.T) {
	for _, args := range [][]string{
		{"remove", "BBBBBBB", "--confirm", idOldHermes},
		{"remove", "--confirm", idOldHermes, "BBBBBBB"},
		{"remove", "--confirm=" + idOldHermes, idOldHermes},
	} {
		fx := newRemoveFixture(t)
		cfg := statusConfig(t, fx.url, fx.fake.apiKey, fx.store.path)
		out, err := captureStdout(t, func() error { return cmdDevice(context.Background(), cfg, args) })
		if err != nil {
			t.Fatalf("%q: %v\n%s", args, err, out)
		}
		if !strings.Contains(out, "✓ BBBBBBB (hermes) is removed from the Hub") || len(fx.fake.deviceDeletes) != 1 {
			t.Fatalf("%q:\n%s", args, out)
		}
	}
	for _, args := range [][]string{{}, {"list"}, {"remove"}, {"remove", "BBBBBBB", "CCCCCCC"}, {"remove", "BBBBBBB", "--yes"}} {
		fx := newRemoveFixture(t)
		cfg := statusConfig(t, fx.url, fx.fake.apiKey, fx.store.path)
		_, err := captureStdout(t, func() error { return cmdDevice(context.Background(), cfg, args) })
		if err == nil || len(fx.fake.deviceDeletes) != 0 {
			t.Fatalf("%q was taken: %v", args, err)
		}
	}
}

// The state file loses the one record and nothing else, keeps its format,
// and is not written at all when it holds no such record.
func TestIssue224_ForgetDeviceDropsOneRecordAndKeepsTheRest(t *testing.T) {
	store := newStateStore(filepath.Join(t.TempDir(), "state.json"))
	if d, err := store.forgetDevice(idOldHermes); d != nil || err != nil {
		t.Fatalf("no file: %+v %v", d, err)
	}
	if _, err := os.Stat(store.path); !os.IsNotExist(err) {
		t.Fatalf("forgetting nothing wrote the state file: %v", err)
	}
	paired := time.Date(2026, 10, 7, 14, 2, 0, 0, time.UTC)
	before, err := store.update(func(st *hubState) error {
		st.Pairing = &pairingCodeState{Scalar: []byte{1, 2, 3}, CreatedAt: paired, ExpiresAt: paired.Add(time.Hour), Failures: 2}
		st.recordDevice(pairedDevice{DeviceID: idOldHermes, Name: "hermes", PairedAt: paired, Vaults: []string{"Notes"}})
		st.recordDevice(pairedDevice{DeviceID: idNewHermes, Name: "hermes", PairedAt: paired, Vaults: []string{"Notes", "Work"}})
		return nil
	})
	if err != nil {
		t.Fatal(err)
	}
	written, _ := os.ReadFile(store.path)
	if d, err := store.forgetDevice(idLaptop); d != nil || err != nil {
		t.Fatalf("an ID without a record: %+v %v", d, err)
	}
	if again, _ := os.ReadFile(store.path); !bytes.Equal(written, again) {
		t.Fatal("forgetting an ID without a record rewrote the state file")
	}
	d, err := store.forgetDevice(idOldHermes)
	if err != nil || d == nil || d.Name != "hermes" || !d.PairedAt.Equal(paired) {
		t.Fatalf("dropped %+v %v", d, err)
	}
	after, err := store.load()
	if err != nil {
		t.Fatal(err)
	}
	if after.Version != stateVersion || !reflect.DeepEqual(after.Pairing, before.Pairing) ||
		len(after.Devices) != 1 || !reflect.DeepEqual(after.Devices[0], before.Devices[1]) {
		t.Fatalf("the state file changed beyond the record:\nbefore %+v\nafter  %+v", before, after)
	}
}
