package bridge

import (
	"bytes"
	"encoding/json"
	"fmt"
	"net"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/syncthing/syncthing/lib/config"
	"github.com/syncthing/syncthing/lib/events"
	"github.com/syncthing/syncthing/lib/protocol"
	"github.com/syncthing/syncthing/lib/tlsutil"
)

// issue341PeerNote is the note peer i holds before it shares the vault: a
// name of its own, so that two peers never hold two versions of one file.
func issue341PeerNote(i int) string { return fmt.Sprintf("note-%d.md", i+1) }

// issue341Relay is a stock strelaysrv on loopback; its token refuses every
// client that does not name it, and it joins no public pool.
type issue341Relay struct {
	uri string
	log string
}

// issue341RelayBinary builds strelaysrv from the pinned Syncthing module in
// the module cache, without patches, once per machine and version.
func issue341RelayBinary(t *testing.T) string {
	t.Helper()
	version, err := exec.Command(filepath.Join("..", "scripts", "build-peer-syncthing.sh"), "--print-version").Output()
	pinned := string(bytes.TrimSpace(version))
	if err != nil || pinned == "" {
		t.Fatalf("resolve the pinned Syncthing version: %v", err)
	}
	modCache, err := exec.Command("go", "env", "GOMODCACHE").Output()
	if err != nil {
		t.Fatalf("go env GOMODCACHE: %v", err)
	}
	src := filepath.Join(strings.TrimSpace(string(modCache)), "github.com", "syncthing", "syncthing@"+pinned)
	if _, err := os.Stat(filepath.Join(src, "cmd", "strelaysrv")); err != nil {
		t.Fatalf("the module cache lacks Syncthing %s (run make patch first): %v", pinned, err)
	}
	dir := t.TempDir()
	if cache, err := os.UserCacheDir(); err == nil {
		dir = filepath.Join(cache, "vaultsync-bridge-relay", pinned)
	}
	bin := filepath.Join(dir, "strelaysrv")
	if info, err := os.Stat(bin); err == nil && info.Size() > 0 {
		return bin
	}
	// 0o700: only this user may put anything next to the binary it runs.
	if err := os.MkdirAll(dir, 0o700); err != nil {
		t.Fatal(err)
	}
	tmp := bin + ".build-" + strconv.Itoa(os.Getpid())
	_ = os.Remove(tmp)
	build := exec.Command("go", "build", "-o", tmp, "./cmd/strelaysrv")
	build.Dir = src
	build.Env = append(os.Environ(), "CGO_ENABLED=0", "GOWORK=off")
	if out, err := build.CombinedOutput(); err != nil {
		t.Fatalf("build strelaysrv %s: %v\n%s", pinned, err, out)
	}
	if err := os.Rename(tmp, bin); err != nil {
		t.Fatal(err)
	}
	return bin
}

func startIssue341Relay(t *testing.T) *issue341Relay {
	t.Helper()
	bin := issue341RelayBinary(t)
	keys := t.TempDir()
	cert, err := tlsutil.NewCertificate(filepath.Join(keys, "cert.pem"), filepath.Join(keys, "key.pem"), "strelaysrv", 365, false)
	if err != nil {
		t.Fatal(err)
	}
	listen := "127.0.0.1:" + strconv.Itoa(freePort(t))
	const token = "issue341-relay"
	logPath := filepath.Join(keys, "relay.log")
	logFile, err := os.Create(logPath)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() {
		logFile.Close()
		if t.Failed() {
			data, _ := os.ReadFile(logPath)
			if len(data) > 8000 {
				data = data[len(data)-8000:]
			}
			t.Logf("--- relay log (tail) ---\n%s", data)
		}
	})
	// -debug logs each join, which the rig waits for.
	cmd := exec.Command(bin, "-listen="+listen, "-keys="+keys, "-protocol=tcp4", "-pools=", "-status-srv=", "-token="+token, "-debug")
	cmd.Stdout, cmd.Stderr = logFile, logFile
	stop, err := startPeerProcess(cmd)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() {
		if left := stop(); len(left) > 0 {
			t.Errorf("the relay left processes behind after its cleanup:\n  %s", strings.Join(left, "\n  "))
		}
	})
	waitFor(t, "the relay to listen", 30*time.Second, func() bool {
		conn, err := net.DialTimeout("tcp", listen, time.Second)
		if err == nil {
			conn.Close()
		}
		return err == nil
	})
	id := protocol.NewDeviceID(cert.Certificate[0])
	return &issue341Relay{uri: "relay://" + listen + "/?id=" + id.String() + "&token=" + token, log: logPath}
}

// waitJoined waits until device has joined the relay. A relay dial that
// fails is retried only after RelayReconnectIntervalM, so nobody dials a
// device before it has joined.
func (r *issue341Relay) waitJoined(t *testing.T, device string) {
	t.Helper()
	waitFor(t, device+" to join the relay", 60*time.Second, func() bool {
		data, err := os.ReadFile(r.log)
		return err == nil && bytes.Contains(data, []byte("Message protocol.JoinRelayRequest from "+device))
	})
}

// issue341Connections keeps the bridge's DeviceConnected and
// DeviceDisconnected events: a reconnect shows there.
type issue341Connections struct {
	mu   sync.Mutex
	seen []events.Event
}

func watchIssue341Connections(t *testing.T) *issue341Connections {
	t.Helper()
	mu.Lock()
	logger := stEvLogger
	mu.Unlock()
	c := &issue341Connections{}
	subscribed := make(chan events.Subscription, 1)
	go func() { subscribed <- logger.Subscribe(events.DeviceConnected | events.DeviceDisconnected) }()
	var sub events.Subscription
	select {
	case sub = <-subscribed:
	case <-time.After(10 * time.Second):
		go func() { (<-subscribed).Unsubscribe() }()
		t.Fatal("Syncthing's event logger took no subscription within 10 s")
	}
	stop := make(chan struct{})
	go func() {
		for {
			select {
			case e, ok := <-sub.C():
				if !ok {
					return
				}
				c.mu.Lock()
				c.seen = append(c.seen, e)
				c.mu.Unlock()
			case <-stop:
				return
			}
		}
	}()
	t.Cleanup(func() {
		close(stop)
		sub.Unsubscribe()
	})
	return c
}

// count returns how many events have been seen so far: a mark to read from.
func (c *issue341Connections) count() int {
	c.mu.Lock()
	defer c.mu.Unlock()
	return len(c.seen)
}

// unchangedSince requires that the bridge neither set up nor lost a
// connection to device after mark.
func (c *issue341Connections) unchangedSince(t *testing.T, mark int, device, when string) {
	t.Helper()
	c.mu.Lock()
	defer c.mu.Unlock()
	for _, e := range c.seen[mark:] {
		if data, _ := e.Data.(map[string]string); data["id"] == device {
			t.Fatalf("%s: the bridge's connection to %s changed: %s %v", when, device, e.Type, data)
		}
	}
}

// types returns the type of every connection the bridge set up to device.
func (c *issue341Connections) types(device string) []string {
	c.mu.Lock()
	defer c.mu.Unlock()
	var types []string
	for _, e := range c.seen {
		if data, _ := e.Data.(map[string]string); e.Type == events.DeviceConnected && data["id"] == device {
			types = append(types, data["type"])
		}
	}
	return types
}

// peerConnType is the type of the peer's connection to the bridge, as the
// peer reports it (2.x also under primary, 1.x only at the top).
func (r *issue341Rig) peerConnType(t *testing.T) string {
	t.Helper()
	var out struct {
		Connections map[string]struct {
			Type    string `json:"type"`
			Primary *struct {
				Type string `json:"type"`
			} `json:"primary"`
		} `json:"connections"`
	}
	r.peer.mustDo(t, http.MethodGet, "/rest/system/connections", nil, &out)
	c := out.Connections[r.bridgeID]
	if c.Primary != nil && c.Primary.Type != "" {
		return c.Primary.Type
	}
	return c.Type
}

// newIssue341Peers is newIssue341Rig for several peers that share the same
// vaults: one rig per peer, all on one bridge. Only the bridge dials, over
// loopback TCP or, with a relay, only through the relay.
func newIssue341Peers(t *testing.T, peers int, relay *issue341Relay, vaults ...string) ([]*issue341Rig, *issue341Connections) {
	t.Helper()
	rigs := make([]*issue341Rig, peers)
	for i := range rigs {
		peer := startPeer(t, peerBinary(t), fmt.Sprintf("issue341-peer-%d", i+1))
		rigs[i] = &issue341Rig{peer: peer}
		for _, vault := range vaults {
			dir := rigs[i].peerDir(vault)
			if err := os.MkdirAll(dir, 0o700); err != nil {
				t.Fatal(err)
			}
			if err := os.WriteFile(filepath.Join(dir, issue341PeerNote(i)), []byte(issue341Note), 0o600); err != nil {
				t.Fatal(err)
			}
			peer.mustDo(t, http.MethodPost, "/rest/config/folders", map[string]any{
				"id":               issue341ID(vault),
				"label":            vault,
				"path":             dir,
				"type":             "sendreceive",
				"rescanIntervalS":  3600,
				"fsWatcherEnabled": false,
				"devices":          []map[string]any{},
			}, nil)
			peer.scanAndSettle(t, issue341ID(vault))
		}
		if relay != nil {
			// The peer's TCP listener goes: the relay is its only address.
			peer.mustDo(t, http.MethodPatch, "/rest/config/options", map[string]any{
				"relaysEnabled":   true,
				"listenAddresses": []string{relay.uri},
			}, nil)
			relay.waitJoined(t, peer.id)
		}
	}

	configDir := testConfigDir(t)
	if errMsg := StartSyncthing(configDir); errMsg != "" {
		t.Fatalf("StartSyncthing() failed: %s", errMsg)
	}
	captureBridgeLog(t, filepath.Join(configDir, "bridge-engine.log"))
	ev := watchIssue341Events(t)
	conns := watchIssue341Connections(t)
	listen := "tcp://127.0.0.1:" + strconv.Itoa(freePort(t))
	if relay != nil {
		listen = relay.uri
	}
	mu.Lock()
	err := commitConfigLocked(func(cfg *config.Configuration) {
		cfg.Options.RawListenAddresses = []string{listen}
		cfg.Options.GlobalAnnEnabled = false
		cfg.Options.LocalAnnEnabled = false
		cfg.Options.NATEnabled = false
		cfg.Options.RelaysEnabled = relay != nil
	})
	mu.Unlock()
	if err != nil {
		t.Fatalf("set the bridge's listen address: %v", err)
	}
	bridgeID := DeviceID()
	for _, r := range rigs {
		r.bridgeID, r.configDir, r.selected, r.ev = bridgeID, configDir, filepath.Join(configDir, "selected"), ev
		// No address: the peer never dials, so each pair has one connection.
		r.peer.mustDo(t, http.MethodPost, "/rest/config/devices", map[string]any{"deviceID": bridgeID, "name": "Bridge"}, nil)
		for _, vault := range vaults {
			r.setPeerSharing(t, vault, true)
		}
	}
	// One peer at a time: in its first minute Syncthing dials, on every pass,
	// each device it is not connected to, also one still in its handshake.
	for i, r := range rigs {
		if errMsg := AddDevice(r.peer.id, fmt.Sprintf("Peer %d", i+1)); errMsg != "" {
			t.Fatalf("AddDevice(peer %d) = %q", i+1, errMsg)
		}
		address := r.peer.listen
		if relay != nil {
			address = relay.uri
		}
		mu.Lock()
		err := commitConfigLocked(func(cfg *config.Configuration) {
			for j := range cfg.Devices {
				if cfg.Devices[j].DeviceID.String() == r.peer.id {
					cfg.Devices[j].Addresses = []string{address}
				}
			}
		})
		mu.Unlock()
		if err != nil {
			t.Fatalf("set the address of peer %d: %v", i+1, err)
		}
		waitFor(t, fmt.Sprintf("the bridge connected to peer %d", i+1), 60*time.Second, func() bool {
			return bridgeConnected(r.peer.id)
		})
	}
	for _, vault := range vaults {
		waitFor(t, "the first offer of "+vault+" by every peer", 60*time.Second, func() bool {
			return !slices.ContainsFunc(rigs, func(r *issue341Rig) bool { return !r.offered(vault) })
		})
		if errMsg := acceptAsDirectChild(issue341ID(vault), vault, rigs[0].bridgeDir(vault), false); errMsg != "" {
			t.Fatalf("accept %s: %q", vault, errMsg)
		}
	}
	for _, vault := range vaults {
		for i, r := range rigs {
			r.waitBridgeHolds(t, vault, r.bridgeDir(vault), issue341PeerNote(i), issue341Note)
		}
	}
	return rigs, conns
}

// issue341OfferedBy returns the devices that offer the vault's share, from
// one read of the pending list.
func issue341OfferedBy(t *testing.T, vault string) []string {
	t.Helper()
	raw := GetPendingFoldersJSON()
	var pending []PendingFolderInfo
	if err := json.Unmarshal([]byte(raw), &pending); err != nil {
		t.Fatalf("read the pending offers: %v: %s", err, raw)
	}
	var devices []string
	for _, p := range pending {
		if p.ID == issue341ID(vault) {
			for _, d := range p.OfferedBy {
				devices = append(devices, d.DeviceID)
			}
		}
	}
	return devices
}

// A vault shared with two devices is offered by both when its removal
// returns; one accept shares it with both, and it syncs with each on the
// connection that was up before the removal.
func TestIssue341_AVaultSharedWithTwoDevicesIsOfferedByBoth(t *testing.T) {
	if testing.Short() {
		t.Skip("real peer processes; skipped in -short")
	}
	rigs, conns := newIssue341Peers(t, 2, nil, "shared")
	connected := make([]string, len(rigs))
	for i, r := range rigs {
		connected[i] = r.connStartedAt(t)
	}
	mark := conns.count()

	start := time.Now()
	if errMsg := RemoveFolder(issue341ID("shared")); errMsg != "" {
		t.Fatalf("RemoveFolder() = %q", errMsg)
	}
	took := time.Since(start).Round(time.Millisecond)
	offeredBy := issue341OfferedBy(t, "shared")
	for i, r := range rigs {
		if !slices.Contains(offeredBy, r.peer.id) {
			t.Fatalf("the share is not offered by peer %d when the removal returned (after %s); offered by %v", i+1, took, offeredBy)
		}
	}
	if rigs[0].configured(t, "shared") {
		t.Fatal("the vault is configured again without an accept")
	}
	t.Logf("offered by both devices when the removal returned, after %s", took)
	for i, r := range rigs {
		r.sameConnection(t, connected[i], fmt.Sprintf("peer %d after the removal", i+1))
	}

	again := filepath.Join(rigs[0].selected, "shared again")
	if errMsg := acceptAsDirectChild(issue341ID("shared"), "shared", again, false); errMsg != "" {
		t.Fatalf("accept the vault again: %q", errMsg)
	}
	var folders []FolderInfo
	if err := json.Unmarshal([]byte(GetFoldersJSON()), &folders); err != nil {
		t.Fatal(err)
	}
	for _, f := range folders {
		if f.ID != issue341ID("shared") {
			continue
		}
		for i, r := range rigs {
			if !slices.Contains(f.DeviceIDs, r.peer.id) {
				t.Fatalf("the vault accepted again is not shared with peer %d: %v", i+1, f.DeviceIDs)
			}
		}
	}
	for i, r := range rigs {
		r.waitBridgeHolds(t, "shared", again, issue341PeerNote(i), issue341Note)
	}
	for i, r := range rigs {
		r.syncsBothWays(t, "shared", again, fmt.Sprintf("after-the-accept-%d", i+1))
	}
	// A note written on the first device reaches the second through the bridge.
	fromFirst := filepath.Join(rigs[1].peerDir("shared"), "from-peer-after-the-accept-1.md")
	waitFor(t, "the first device's note on the second device", 60*time.Second, func() bool {
		_, err := os.Stat(fromFirst)
		return err == nil
	})
	for i, r := range rigs {
		r.sameConnection(t, connected[i], fmt.Sprintf("peer %d after the accept", i+1))
		conns.unchangedSince(t, mark, r.peer.id, fmt.Sprintf("peer %d after the accept", i+1))
	}
}

// The reported case, with a relay as the only path between the bridge and
// the peer: the removed vault is offered again, accepted, and syncs, all on
// the relay connection that was set up first.
func TestIssue341_OverARelay(t *testing.T) {
	if testing.Short() {
		t.Skip("real peer and relay processes; skipped in -short")
	}
	relay := startIssue341Relay(t)
	rigs, conns := newIssue341Peers(t, 1, relay, "removed", "kept")
	r := rigs[0]
	connected := r.connStartedAt(t)
	mark := conns.count()
	overTheRelay := func(when string) {
		t.Helper()
		bridgeTypes, peerType := conns.types(r.peer.id), r.peerConnType(t)
		if len(bridgeTypes) == 0 || slices.ContainsFunc(bridgeTypes, func(typ string) bool { return !strings.HasPrefix(typ, "relay-") }) || !strings.HasPrefix(peerType, "relay-") {
			t.Fatalf("%s: the bridge set up %v and the peer holds %q, want relay connections only", when, bridgeTypes, peerType)
		}
		conns.unchangedSince(t, mark, r.peer.id, when)
		t.Logf("%s: %v on the bridge, %s on the peer", when, bridgeTypes, peerType)
	}
	overTheRelay("after the setup")

	r.removeAndExpectTheOffer(t, "removed")
	if got := issue341PendingSnapshot(t); !strings.Contains(got, issue341ID("removed")+` "removed" by `) {
		t.Fatalf("the offer does not carry the peer's label: %s", got)
	}
	if got, err := os.ReadFile(filepath.Join(r.bridgeDir("removed"), issue341PeerNote(0))); err != nil || string(got) != issue341Note {
		t.Fatalf("the removed vault's note: %q, %v", got, err)
	}
	r.syncsBothWays(t, "kept", r.bridgeDir("kept"), "after-the-removal")
	r.sameConnection(t, connected, "after the removal")
	overTheRelay("after the removal")

	again := filepath.Join(r.selected, "removed again")
	if errMsg := acceptAsDirectChild(issue341ID("removed"), "removed", again, false); errMsg != "" {
		t.Fatalf("accept the removed vault again: %q", errMsg)
	}
	r.waitBridgeHolds(t, "removed", again, issue341PeerNote(0), issue341Note)
	r.syncsBothWays(t, "removed", again, "after-the-accept")
	r.syncsBothWays(t, "kept", r.bridgeDir("kept"), "after-the-accept")
	r.sameConnection(t, connected, "after the accept")
	overTheRelay("after the accept")
}
