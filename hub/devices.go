package main

import (
	"bufio"
	"context"
	"errors"
	"flag"
	"fmt"
	"io"
	"os"
	"strings"
	"time"
)

// `vaultsync-hub device remove` takes a device the Hub no longer needs off
// the Hub (#224, decision 094): a computer set up again after
// `vaultsync uninstall --remove-data` pairs under a new identity, and the old
// one would stay on every vault for good.
//
// A removal deletes exactly two entries — the device in the Hub's Syncthing,
// whose own DELETE also takes it out of every folder's device list in the
// same change, and its record in the Hub's state file — in that order, and
// only for a device the operator names by its ID and confirms. No folder
// object is sent, and no file is read, written, moved or deleted, on the Hub
// or on the device: a forgotten device is sent nothing but the end of its
// connection, and the Hub only drops its copy of what that device announced.

const deviceUsage = "usage: device remove ID [--confirm FULL-ID]"

// removeOptions is what a removal needs besides the Hub's Syncthing.
type removeOptions struct {
	out io.Writer
	// confirm is --confirm: the device's full ID, which removes it without
	// the question. Empty: ask on the terminal.
	confirm string
	// terminal opens the terminal to ask on; an error means there is none.
	terminal func() (io.ReadCloser, error)
	// forget drops the device's record from the Hub's state file and returns
	// it, or nil when the file holds none (stateStore.forgetDevice).
	forget func(deviceID string) (*pairedDevice, error)
	// records reads the records the state file holds (stateStore.load).
	records func() ([]pairedDevice, error)
}

func cmdDevice(ctx context.Context, cfg config, args []string) error {
	if len(args) == 0 || args[0] != "remove" {
		return errors.New(deviceUsage)
	}
	fs := flag.NewFlagSet("device remove", flag.ContinueOnError)
	confirm := fs.String("confirm", "", "the device's full ID: removes it without asking, for scripts")
	// The ID may stand before or after --confirm.
	if err := fs.Parse(args[1:]); err != nil {
		return err
	}
	if fs.NArg() == 0 {
		return errors.New(deviceUsage)
	}
	id := fs.Arg(0)
	if err := fs.Parse(fs.Args()[1:]); err != nil {
		return err
	}
	if fs.NArg() != 0 {
		return errors.New(deviceUsage)
	}
	client, err := connect(ctx, cfg, 10*time.Second)
	if err != nil {
		return fmt.Errorf("the Hub's Syncthing did not answer (%v). Nothing was removed", err)
	}
	store := newStateStore(cfg.statePath)
	return removeDevice(ctx, client, id, removeOptions{
		out:      os.Stdout,
		confirm:  *confirm,
		terminal: openTerminal,
		forget:   store.forgetDevice,
		records: func() ([]pairedDevice, error) {
			st, err := store.load()
			if err != nil {
				return nil, err
			}
			return st.Devices, nil
		},
	})
}

// openTerminal is the terminal the question is asked on: /dev/tty, which a
// `docker compose exec` without -T provides and a script usually does not.
func openTerminal() (io.ReadCloser, error) {
	f, err := openTTY()
	if err != nil {
		return nil, err
	}
	return ttyFile{f}, nil
}

type ttyFile struct{ *os.File }

func (t ttyFile) Close() error {
	closeTTY(t.File)
	return nil
}

// removeDevice removes the device arg names from the Hub (decision 094).
func removeDevice(ctx context.Context, client *SyncthingClient, arg string, o removeOptions) error {
	want, short, err := parseDeviceArg(arg)
	if err != nil {
		return err
	}
	unreachable := func(err error) error {
		return fmt.Errorf("the Hub's Syncthing did not answer (%v). Nothing was removed", err)
	}
	myID, err := client.MyID(ctx)
	if err != nil {
		return unreachable(err)
	}
	devices, err := client.Devices(ctx)
	if err != nil {
		return unreachable(err)
	}
	var matches []deviceConfig
	for _, d := range devices {
		if (short && shortDeviceID(d.DeviceID) == want) || (!short && d.DeviceID == want) {
			matches = append(matches, d)
		}
	}
	switch {
	case len(matches) == 0:
		// The engine answered that it has no such device.
		return forgetLeftover(want, short, o)
	case len(matches) > 1:
		var ids []string
		for _, d := range matches {
			ids = append(ids, d.DeviceID)
		}
		return fmt.Errorf("the short ID %s matches %d devices (%s): name the one to remove by its full device ID. Nothing was removed", want, len(matches), strings.Join(ids, ", "))
	}
	d := matches[0]
	if d.DeviceID == myID {
		return fmt.Errorf("%s is this Hub itself, which cannot be removed. Nothing was removed", d.DeviceID)
	}
	var introducers []string
	for _, x := range devices {
		if x.DeviceID != myID && x.Introducer {
			introducers = append(introducers, deviceLabel(x))
		}
	}
	if len(introducers) > 0 {
		verb := "is"
		if len(introducers) > 1 {
			verb = "are"
		}
		return fmt.Errorf("%s %s marked as an introducer in the Hub's Syncthing, and an introducer could add a removed device back. Turn that setting off in the Hub's Syncthing Web UI first (VaultSync never sets it). Nothing was removed", strings.Join(introducers, ", "), verb)
	}
	if err := refuseConnected(ctx, client, d); err != nil {
		return err
	}
	folders, err := client.Folders(ctx)
	if err != nil {
		return unreachable(err)
	}
	vaults, alone := vaultsOf(folders, myID, d.DeviceID)
	seen, known := readLastSeen(ctx, client)[d.DeviceID]
	describeRemoval(o.out, d, seen, known, vaults, alone)

	if err := confirmRemoval(d, o); err != nil {
		return err
	}
	// The question may have waited: a device that connected meanwhile stays.
	// A device can still connect between this look and the removal; that
	// costs no file (decision 094), only the connection.
	if err := refuseConnected(ctx, client, d); err != nil {
		return err
	}
	if err := client.RemoveDevice(ctx, d.DeviceID); err != nil {
		return fmt.Errorf("the Hub's Syncthing answered the removal of %s with an error (%v). Run `vaultsync-hub status` to see whether it is still listed; if it is not, run this command again with its full ID, %s, to drop its record", deviceLabel(d), err, d.DeviceID)
	}
	if err := checkRemoved(ctx, client, d.DeviceID); err != nil {
		return fmt.Errorf("after the removal of %s: %v", deviceLabel(d), err)
	}
	if _, err := o.forget(d.DeviceID); err != nil {
		return fmt.Errorf("%s is removed from the Hub's Syncthing and from its vaults, but its record in the Hub's state file could not be dropped (%v). No file was touched. Run `vaultsync-hub device remove %s` again to drop the record", deviceLabel(d), err, d.DeviceID)
	}
	if len(vaults) == 0 {
		fmt.Fprintf(o.out, "✓ %s is removed from the Hub.\n", deviceLabel(d))
	} else {
		fmt.Fprintf(o.out, "✓ %s is removed from the Hub and from %s.\n", deviceLabel(d), strings.Join(vaults, ", "))
	}
	fmt.Fprintln(o.out, "  No file was touched. It does not sync with this Hub again by itself.")
	return nil
}

// parseDeviceArg reads a device ID as `status` and Syncthing show it: the
// full ID with its dashes, or its first group, the short ID. Case does not
// matter; a name is no ID.
func parseDeviceArg(arg string) (id string, short bool, err error) {
	id = strings.ToUpper(strings.TrimSpace(arg))
	if looksLikeDeviceID(id) {
		return id, false, nil
	}
	if len(id) == 7 && looksLikeDeviceID(strings.TrimSuffix(strings.Repeat(id+"-", 8), "-")) {
		return id, true, nil
	}
	return "", false, fmt.Errorf("%q is not a device ID. Name a device by its short ID or its full device ID, as `vaultsync-hub status` lists them, not by its name. Nothing was removed", arg)
}

// forgetLeftover handles an ID the Hub's Syncthing has no device for. Its
// record in the state file is left by a removal whose second write failed,
// or by a pairing that was recorded and never registered (decision 097); it
// is dropped for exactly the full ID named, without the question — the
// engine changes nothing, and nothing but the record goes.
func forgetLeftover(want string, short bool, o removeOptions) error {
	if short {
		if recs, err := o.records(); err == nil {
			for _, r := range recs {
				if shortDeviceID(r.DeviceID) == want {
					return fmt.Errorf("no device of this Hub has the short ID %s. The Hub's state file still records %s (%s) from its pairing: run `vaultsync-hub device remove %s` to drop that record. Nothing was removed", want, r.DeviceID, displayName(r.Name), r.DeviceID)
				}
			}
		}
		return fmt.Errorf("no device of this Hub has the short ID %s; `vaultsync-hub status` lists each device by its short ID. Nothing was removed", want)
	}
	dropped, err := o.forget(want)
	if err != nil {
		return fmt.Errorf("no device of this Hub has the ID %s, and its record in the Hub's state file could not be read or dropped (%v). Nothing was removed", want, err)
	}
	if dropped == nil {
		return fmt.Errorf("no device of this Hub has the ID %s; `vaultsync-hub status` lists each device by its short ID. Nothing was removed", want)
	}
	fmt.Fprintf(o.out, "The Hub's Syncthing has no device %s. Its record in the Hub's state file (%s, paired %s) is dropped now.\n",
		want, displayName(dropped.Name), dropped.PairedAt.Local().Format("2006-01-02"))
	return nil
}

func refuseConnected(ctx context.Context, client *SyncthingClient, d deviceConfig) error {
	connected, err := client.ConnectedDevices(ctx)
	if err != nil {
		return fmt.Errorf("the Hub's Syncthing did not say whether %s is connected (%v). Nothing was removed", deviceLabel(d), err)
	}
	if connected[d.DeviceID] {
		return fmt.Errorf("%s is connected right now. Stop VaultSync on that device first, then run this again; a lost device that still connects: pause it in the Hub's Syncthing Web UI, then remove it. Nothing was removed", deviceLabel(d))
	}
	return nil
}

// vaultsOf returns the names of the vaults shared with deviceID, and those
// it is the only device of besides the Hub, each cleaned as `status` shows
// it (vaultRowName): a vault's name comes from the device that made it, and
// these names are what the operator confirms a removal on.
func vaultsOf(folders []folderConfig, myID, deviceID string) (vaults, alone []string) {
	for _, f := range folders {
		shared, others := false, 0
		for _, fd := range f.Devices {
			switch fd.DeviceID {
			case deviceID:
				shared = true
			case myID:
			default:
				others++
			}
		}
		if !shared {
			continue
		}
		label := vaultRowName(vaultInfo{ID: f.ID, Label: f.Label})
		vaults = append(vaults, label)
		if others == 0 {
			alone = append(alone, label)
		}
	}
	return vaults, alone
}

func describeRemoval(out io.Writer, d deviceConfig, seen time.Time, seenKnown bool, vaults, alone []string) {
	lastSeen := "unknown"
	switch {
	case !seenKnown:
	case !seen.After(time.Unix(0, 0)):
		lastSeen = "never"
	default:
		lastSeen = seen.Local().Format("2006-01-02 15:04 MST")
	}
	shared := "none"
	if len(vaults) > 0 {
		shared = strings.Join(vaults, ", ")
	}
	fmt.Fprintf(out, "Device %s\n", deviceLabel(d))
	fmt.Fprintf(out, "  Device ID:  %s\n", d.DeviceID)
	fmt.Fprintf(out, "  Last seen:  %s\n", lastSeen)
	fmt.Fprintf(out, "  Vaults:     %s\n", shared)
	for _, v := range alone {
		fmt.Fprintf(out, "  %s is then shared with no device. It stays on the Hub with all its files.\n", v)
	}
	fmt.Fprintln(out)
	fmt.Fprintln(out, "Removing it takes this device off the Hub and out of every vault above.")
	fmt.Fprintln(out, "No file is touched, on the Hub or on the device.")
	fmt.Fprintln(out, "It will not sync with this Hub again by itself, and pairing it again does")
	fmt.Fprintln(out, "not bring it back. What does (decision 094):")
	fmt.Fprintln(out, "  - in the Hub's Syncthing Web UI: add the device, then share its vaults with it again;")
	fmt.Fprintln(out, "  - on an iPhone: remove the vault in VaultSync, then add the Hub with a new code;")
	fmt.Fprintln(out, "  - on a computer: vaultsync uninstall --remove-data, then set it up again into an")
	fmt.Fprintln(out, "    empty folder.")
}

// confirmRemoval is the operator's word for this device: --confirm with its
// full ID, or its short ID typed on the terminal. There is no --yes.
func confirmRemoval(d deviceConfig, o removeOptions) error {
	short := shortDeviceID(d.DeviceID)
	if c := strings.TrimSpace(o.confirm); c != "" {
		if strings.EqualFold(c, d.DeviceID) {
			return nil
		}
		return fmt.Errorf("--confirm names %q, not %s's full device ID. Nothing was removed", c, deviceLabel(d))
	}
	tty, err := o.terminal()
	if err != nil {
		return errors.New("there is no terminal to ask on: to remove it from a script, add --confirm with its full device ID, shown above. Nothing was removed")
	}
	defer tty.Close()
	fmt.Fprintf(o.out, "Type %s to remove it; anything else keeps it: ", short)
	line, err := bufio.NewReader(tty).ReadString('\n')
	if err != nil && !errors.Is(err, io.EOF) {
		return fmt.Errorf("reading the answer: %v. Nothing was removed", err)
	}
	if !strings.EqualFold(strings.TrimSpace(line), short) {
		if line == "" || !strings.HasSuffix(line, "\n") {
			fmt.Fprintln(o.out)
		}
		return fmt.Errorf("%s was not typed. Nothing was removed", short)
	}
	return nil
}

// checkRemoved reads back what the engine holds: the device is gone, and no
// vault is shared with it.
func checkRemoved(ctx context.Context, client *SyncthingClient, deviceID string) error {
	devices, err := client.Devices(ctx)
	if err != nil {
		return fmt.Errorf("the Hub's Syncthing did not answer when asked whether the device is gone (%v); run `vaultsync-hub status`", err)
	}
	for _, d := range devices {
		if d.DeviceID == deviceID {
			return errors.New("the Hub's Syncthing still lists the device")
		}
	}
	folders, err := client.Folders(ctx)
	if err != nil {
		return fmt.Errorf("the Hub's Syncthing did not answer when asked for its vaults (%v); run `vaultsync-hub status`", err)
	}
	for _, f := range folders {
		for _, fd := range f.Devices {
			if fd.DeviceID == deviceID {
				return fmt.Errorf("the Hub's Syncthing still shares %s with the device", vaultRowName(vaultInfo{ID: f.ID, Label: f.Label}))
			}
		}
	}
	return nil
}

// deviceLabel names a device as `status` does: short ID first, then its
// cleaned name (decision 061).
func deviceLabel(d deviceConfig) string {
	return shortDeviceID(d.DeviceID) + " (" + displayName(d.Name) + ")"
}

func displayName(name string) string {
	if n := sanitizeName(name); n != "" {
		return n
	}
	return "unnamed"
}
