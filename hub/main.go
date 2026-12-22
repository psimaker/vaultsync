// vaultsync-hub is the coordinator of a VaultSync Hub: a self-hosted Syncthing
// instance that pairs Obsidian devices with a short code instead of device IDs
// and Web UIs.
//
// Hub side (inside the container, or on any host running the stack):
//
//	vaultsync-hub init                 apply the Hub defaults (idempotent)
//	vaultsync-hub serve                run discovery + pairing (the container's command)
//	vaultsync-hub code                 issue a new pairing code (24 h) + QR
//	vaultsync-hub status               device ID, vaults, paired devices
//	vaultsync-hub vault list|create NAME|adopt NAME
//	vaultsync-hub device remove ID     remove a device the Hub no longer needs
//
// Device side (a computer with its own Syncthing):
//
//	vaultsync-hub pair --code WORD-WORD-NN [--vault NAME] [--create] [--path DIR] [--hub HOST:PORT]
package main

import (
	"bufio"
	"context"
	"errors"
	"flag"
	"fmt"
	"io"
	"net"
	"os"
	"os/signal"
	"path/filepath"
	"runtime"
	"strconv"
	"strings"
	"syscall"
	"time"

	"github.com/psimaker/vaultsync/hub/join"
	"github.com/psimaker/vaultsync/hub/pairing"
)

// version is stamped by the Dockerfile / release build.
var version = "dev"

const (
	defaultPort       = 8390
	defaultHubName    = "VaultSync Hub"
	pairingCodeTTL    = 24 * time.Hour
	syncthingWaitInit = 120 * time.Second
)

type config struct {
	apiURL      string // SYNCTHING_API_URL override; empty = from config.xml
	statePath   string
	vaultsRoot  string // as Syncthing sees it
	vaultsLocal string // as this process sees it
	port        int
	hubName     string
}

func loadConfig() (config, error) {
	c := config{
		apiURL:      strings.TrimSpace(os.Getenv("SYNCTHING_API_URL")),
		statePath:   strings.TrimSpace(os.Getenv("VAULTSYNC_HUB_STATE")),
		vaultsRoot:  strings.TrimSpace(os.Getenv("VAULTSYNC_HUB_VAULTS")),
		vaultsLocal: strings.TrimSpace(os.Getenv("VAULTSYNC_HUB_VAULTS_LOCAL")),
		port:        defaultPort,
		hubName:     strings.TrimSpace(os.Getenv("VAULTSYNC_HUB_NAME")),
	}
	if p := strings.TrimSpace(os.Getenv("VAULTSYNC_HUB_PORT")); p != "" {
		n, err := strconv.Atoi(p)
		if err != nil || n < 1 || n > 65535 {
			return c, fmt.Errorf("VAULTSYNC_HUB_PORT=%q is not a valid port", p)
		}
		c.port = n
	}
	if c.statePath == "" {
		c.statePath = defaultStatePath()
	}
	if c.vaultsRoot == "" {
		c.vaultsRoot = "/var/syncthing/vaults"
	}
	if c.vaultsLocal == "" {
		c.vaultsLocal = c.vaultsRoot
	}
	if c.hubName == "" {
		c.hubName = defaultHubName
	}
	return c, nil
}

func defaultStatePath() string {
	if runtime.GOOS == "linux" {
		if st, err := os.Stat("/var/lib/vaultsync-hub"); err == nil && st.IsDir() {
			return "/var/lib/vaultsync-hub/state.json"
		}
	}
	base := strings.TrimSpace(os.Getenv("XDG_STATE_HOME"))
	if base == "" {
		home, _ := os.UserHomeDir()
		base = filepath.Join(home, ".local", "state")
	}
	return filepath.Join(base, "vaultsync-hub", "state.json")
}

func main() {
	if err := run(os.Args[1:]); err != nil {
		fmt.Fprintln(os.Stderr, "error:", err)
		os.Exit(1)
	}
}

func run(args []string) error {
	if len(args) == 0 {
		usage()
		return errors.New("a command is required")
	}
	cmd, rest := args[0], args[1:]
	switch cmd {
	case "version", "--version", "-v":
		fmt.Println("vaultsync-hub", version)
		return nil
	case "help", "--help", "-h":
		usage()
		return nil
	}
	cfg, err := loadConfig()
	if err != nil {
		return err
	}
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()
	switch cmd {
	case "init":
		return cmdInit(ctx, cfg, rest)
	case "serve":
		return cmdServe(ctx, cfg, rest)
	case "code":
		return cmdCode(ctx, cfg, rest)
	case "status":
		return cmdStatus(ctx, cfg)
	case "vault":
		return cmdVault(ctx, cfg, rest)
	case "device":
		return cmdDevice(ctx, cfg, rest)
	case "pair":
		return cmdPair(ctx, cfg, rest)
	default:
		usage()
		return fmt.Errorf("unknown command %q", cmd)
	}
}

func usage() {
	fmt.Fprint(os.Stderr, `vaultsync-hub — VaultSync Hub coordinator

Hub commands:
  init                       apply the Hub defaults to Syncthing (safe to repeat)
  serve                      run LAN discovery and the pairing service
  code [--no-qr] [--address IP]
                             issue a new pairing code (valid 24 hours) and
                             its QR code for VaultSync on iPhone
  status                     show device ID, vaults and paired devices
  vault list                 list vaults
  vault create NAME          create an empty vault
  vault adopt NAME           turn an existing directory under the vaults root into a vault
  device remove ID [--confirm FULL-ID]
                             remove a device the Hub no longer needs, by its
                             short or full ID; asks first, touches no file

Device commands (this computer runs its own Syncthing):
  pair --code WORD-WORD-NN   pair with a Hub on the same network
       [--vault NAME]        vault to join (or create with --create)
       [--path DIR]          local directory for the vault (accepts the share)
       [--hub HOST:PORT]     skip discovery
       [--name NAME]         how this device appears on the Hub

Environment: SYNCTHING_CONFIG, SYNCTHING_API_URL, VAULTSYNC_HUB_STATE,
             VAULTSYNC_HUB_VAULTS, VAULTSYNC_HUB_PORT, VAULTSYNC_HUB_NAME
`)
}

// connect finds the Hub's Syncthing. throughMigration: wait while Syncthing
// migrates its database (serve, init) instead of saying so at once (status,
// vault) — decision 100.
func connect(ctx context.Context, cfg config, wait time.Duration, throughMigration bool) (*SyncthingClient, error) {
	client, det, err := waitForSyncthing(ctx, cfg.apiURL, wait, throughMigration, func(msg string) { fmt.Println(msg) })
	if err != nil {
		return nil, err
	}
	_ = det
	return client, nil
}

// --- init -------------------------------------------------------------------

func cmdInit(ctx context.Context, cfg config, args []string) error {
	fs := flag.NewFlagSet("init", flag.ContinueOnError)
	keepName := fs.Bool("keep-name", false, "do not rename the Syncthing device")
	if err := fs.Parse(args); err != nil {
		return err
	}
	client, err := connect(ctx, cfg, syncthingWaitInit, true)
	if err != nil {
		return err
	}
	myID, err := applyHubDefaults(ctx, client, cfg.hubName, !*keepName)
	if err != nil {
		return err
	}
	fmt.Println("Hub is configured.")
	fmt.Println("Device ID:", myID)
	return nil
}

// applyHubDefaults makes the Syncthing instance behave like a Hub. Every step
// is idempotent; nothing here touches folders or devices that already exist.
func applyHubDefaults(ctx context.Context, client *SyncthingClient, hubName string, rename bool) (string, error) {
	myID, err := client.MyID(ctx)
	if err != nil {
		return "", err
	}
	if rename {
		if err := client.PatchDevice(ctx, myID, map[string]any{"name": hubName}); err != nil {
			return "", fmt.Errorf("set device name: %w", err)
		}
	}
	opts, err := client.Options(ctx)
	if err != nil {
		return "", err
	}
	patch := map[string]any{
		"startBrowser":          false,
		"crashReportingEnabled": false,
		"globalAnnounceEnabled": true,
		"localAnnounceEnabled":  true,
		"relaysEnabled":         true,
		"natEnabled":            true,
	}
	// Usage reporting: decline only while the operator has not decided (0);
	// an explicit accept (>0) or decline (-1) stays as it is.
	if v, ok := opts["urAccepted"].(float64); ok && v == 0 {
		patch["urAccepted"] = -1
	}
	if err := client.PatchOptions(ctx, patch); err != nil {
		return "", fmt.Errorf("set options: %w", err)
	}
	if err := client.PatchFolderDefaults(ctx, map[string]any{
		"type":             "sendreceive",
		"rescanIntervalS":  hubRescanIntervalS,
		"fsWatcherEnabled": true,
		"fsWatcherDelayS":  hubFSWatcherDelayS,
		"ignorePerms":      true,
		"autoNormalize":    true,
		"maxConflicts":     hubMaxConflicts,
		"versioning":       hubVersioning(),
	}); err != nil {
		return "", fmt.Errorf("set folder defaults: %w", err)
	}
	return myID, nil
}

// --- serve ------------------------------------------------------------------

func cmdServe(ctx context.Context, cfg config, args []string) error {
	fs := flag.NewFlagSet("serve", flag.ContinueOnError)
	listen := fs.String("listen", "", "pairing listen address (default: all interfaces on VAULTSYNC_HUB_PORT)")
	noDiscovery := fs.Bool("no-discovery", false, "do not answer LAN discovery probes")
	if err := fs.Parse(args); err != nil {
		return err
	}
	client, err := connect(ctx, cfg, syncthingWaitInit, true)
	if err != nil {
		return err
	}
	if _, err := applyHubDefaults(ctx, client, cfg.hubName, true); err != nil {
		return err
	}
	store := newStateStore(cfg.statePath)
	if _, err := store.load(); err != nil {
		return err
	}
	prov := newProvisioner(client, cfg.vaultsRoot, cfg.vaultsLocal)
	srv := newPairingServer(store, prov, cfg.hubName, version)
	addr := *listen
	port := cfg.port
	if addr == "" {
		addr = ":" + strconv.Itoa(port)
	} else {
		// Discovery must advertise the port pairing actually listens on.
		_, p, err := net.SplitHostPort(addr)
		if err != nil {
			return fmt.Errorf("--listen must be host:port: %w", err)
		}
		if port, err = strconv.Atoi(p); err != nil || port < 1 || port > 65535 {
			return fmt.Errorf("--listen has an invalid port %q", p)
		}
	}
	errCh := make(chan error, 2)
	if !*noDiscovery {
		go func() { errCh <- serveDiscovery(ctx, port, cfg.hubName, srv.logf) }()
	}
	go func() { errCh <- servePairingHTTP(ctx, addr, srv) }()
	srv.logf("vaultsync-hub %s: pairing on %s, discovery on udp/%d", version, addr, port)
	select {
	case <-ctx.Done():
		return nil
	case err := <-errCh:
		return err
	}
}

// --- code -------------------------------------------------------------------

func cmdCode(ctx context.Context, cfg config, args []string) error {
	fs := flag.NewFlagSet("code", flag.ContinueOnError)
	noQR := fs.Bool("no-qr", false, "print the pairing link without drawing it as a QR code")
	address := fs.String("address", "", "this Hub's LAN address for the QR link (IP[:PORT]; default: the address of its default route, when private)")
	if err := fs.Parse(args); err != nil {
		return err
	}
	hubAddr, err := advertisedAddress(*address, cfg.port)
	if err != nil {
		return err
	}
	code, err := pairing.GenerateCode()
	if err != nil {
		return err
	}
	store := newStateStore(cfg.statePath)
	now := time.Now()
	if _, err := store.update(func(st *hubState) error {
		st.Pairing = &pairingCodeState{
			Scalar:    passwordScalarForCode(code),
			CreatedAt: now,
			ExpiresAt: now.Add(pairingCodeTTL),
		}
		return nil
	}); err != nil {
		return err
	}
	link := pairing.Link(code, hubAddr)
	fmt.Println()
	fmt.Println("  Pairing code (valid 24 hours, on this network only):")
	fmt.Println()
	fmt.Printf("      %s\n", code)
	fmt.Println()
	fmt.Println("  On the next device:  curl -fsSL https://vaultsync.eu/setup.sh | sh")
	fmt.Println("  In VaultSync on iPhone: Add Hub, then enter this code or scan the QR code:")
	fmt.Println()
	if !*noQR {
		// The code is stored already; a drawing failure costs only the QR.
		if qr, err := renderQR(link); err == nil {
			fmt.Print(qr)
			fmt.Println()
		}
	}
	fmt.Printf("  Pairing link: %s\n", link)
	fmt.Println()
	_ = ctx
	return nil
}

// advertisedAddress is the hub= of the pairing link: the operator's --address
// (a private, loopback or link-local IP of this Hub; the pairing port when
// none is given) or, by default, the source address of this host's default
// route when it is private. That default is a hint, not a fact — a VPN can
// own the default route — so the app offers discovery whenever the address
// does not answer. Empty means no hub= (the app searches the network).
func advertisedAddress(explicit string, port int) (string, error) {
	explicit = strings.TrimSpace(explicit)
	if explicit != "" {
		if _, _, err := net.SplitHostPort(explicit); err != nil {
			// No port given: the pairing port, not the protocol default —
			// VAULTSYNC_HUB_PORT may differ.
			switch {
			case strings.HasPrefix(explicit, "[") && strings.HasSuffix(explicit, "]"):
				explicit += ":" + strconv.Itoa(port)
			case strings.Count(explicit, ":") != 1:
				explicit = net.JoinHostPort(explicit, strconv.Itoa(port))
			}
		}
		addr, err := pairing.LocalHubAddress(explicit)
		if err != nil {
			return "", fmt.Errorf("--address must be this Hub's IP address on your local network, e.g. 192.168.1.20 (%w)", err)
		}
		return addr, nil
	}
	if ip := defaultRouteIPv4(); ip != nil && ip.IsPrivate() {
		return net.JoinHostPort(ip.String(), strconv.Itoa(port)), nil
	}
	return "", nil
}

// defaultRouteIPv4 returns the local address of the default IPv4 route. A UDP
// "connection" only consults the routing table: no packet is sent, and
// 192.0.2.1 (TEST-NET-1) is never reached.
func defaultRouteIPv4() net.IP {
	conn, err := net.Dial("udp4", "192.0.2.1:9")
	if err != nil {
		return nil
	}
	defer conn.Close()
	if a, ok := conn.LocalAddr().(*net.UDPAddr); ok {
		return a.IP.To4()
	}
	return nil
}

// fileCount words a vault's count: the Hub reports unknownFiles when it
// does not know (vaultFiles — content its index has not seen, a paused
// folder, a status it could not read), and one file is "1 file" (#223).
func fileCount(n int64) string {
	switch {
	case n < 0:
		return "unknown"
	case n == 1:
		return "1 file"
	default:
		return fmt.Sprintf("%d files", n)
	}
}

// --- status -----------------------------------------------------------------

func cmdStatus(ctx context.Context, cfg config) error {
	client, err := connect(ctx, cfg, 10*time.Second, false)
	if err != nil {
		return err
	}
	myID, err := client.MyID(ctx)
	if err != nil {
		return err
	}
	prov := newProvisioner(client, cfg.vaultsRoot, cfg.vaultsLocal)
	vaults, err := prov.listVaults(ctx)
	if err != nil {
		return err
	}
	devices, err := client.Devices(ctx)
	if err != nil {
		return err
	}
	connected, _ := client.ConnectedDevices(ctx)
	st, err := newStateStore(cfg.statePath).load()
	if err != nil {
		return err
	}
	fmt.Println("VaultSync Hub", version)
	fmt.Println("Device ID:  ", myID)
	if p, err := st.activePairing(time.Now()); err == nil {
		fmt.Printf("Pairing:     open until %s\n", p.ExpiresAt.Local().Format("2006-01-02 15:04"))
	} else {
		fmt.Println("Pairing:     closed (run `vaultsync-hub code` to open)")
	}
	fmt.Println()
	fmt.Printf("Vaults (%d):\n", len(vaults))
	for _, v := range vaults {
		fmt.Printf("  %-32s %14s   shared with %d device(s)\n", vaultRowName(v), fileCount(v.Files), len(v.SharedWith))
	}
	fmt.Println()
	// Like the connections, when each device was last seen is a hint: a
	// status that cannot read it still answers (setup waits for status).
	lastSeen := readLastSeen(ctx, client)
	fmt.Printf("Devices (%d):\n", len(devices)-1)
	for _, d := range devices {
		if d.DeviceID == myID {
			continue
		}
		seen, known := lastSeen[d.DeviceID]
		fmt.Println(deviceRow(d, connected[d.DeviceID], seen, known))
	}
	return nil
}

// deviceRow is one device in `status`: its short ID first — the one field a
// name cannot write, so no name can move it (decision 061) — then its name,
// cleaned like every name the Hub keeps, then "connected" or when it was last
// seen. Two devices of one name, such as a computer set up again under a new
// identity, differ by their short IDs (#224, decision 094).
func deviceRow(d deviceConfig, connected bool, lastSeen time.Time, lastSeenKnown bool) string {
	name := sanitizeName(d.Name)
	if name == "" {
		name = "(unnamed)"
	}
	state := "connected"
	if !connected {
		state = "offline"
		switch {
		case !lastSeenKnown:
		case !lastSeen.After(time.Unix(0, 0)):
			// Syncthing reports 1970-01-01 for a device it has never seen.
			state += ", never seen"
		default:
			// With its zone: the Hub's image has no zone data, so it is UTC there.
			state += ", last seen " + lastSeen.Local().Format("2006-01-02 15:04 MST")
		}
	}
	return fmt.Sprintf("  %-7s  %-32s %s", shortDeviceID(d.DeviceID), name, state)
}

// shortDeviceID is the first group of a device ID: what Syncthing shows as a
// device's short ID.
func shortDeviceID(id string) string {
	short, _, _ := strings.Cut(id, "-")
	return short
}

// vaultRowName is a vault's name in `status`, cleaned like a device's name
// beside it (decision 061): a device that creates a vault names it. One
// that cleans to nothing shows the vault's ID.
func vaultRowName(v vaultInfo) string {
	if name := sanitizeName(v.Label); name != "" {
		return name
	}
	return v.ID
}

// lastSeenWait bounds the read of the device statistics: a hint must not
// hold up `status`, which the setup link calls in a loop until it answers.
var lastSeenWait = 3 * time.Second

// readLastSeen returns when Syncthing last saw each device, or nothing when
// it cannot be read within lastSeenWait.
func readLastSeen(ctx context.Context, client *SyncthingClient) map[string]time.Time {
	ctx, cancel := context.WithTimeout(ctx, lastSeenWait)
	defer cancel()
	var stats map[string]struct {
		LastSeen time.Time `json:"lastSeen"`
	}
	if err := client.Get(ctx, "/rest/stats/device", &stats); err != nil {
		return nil
	}
	out := make(map[string]time.Time, len(stats))
	for id, s := range stats {
		out[id] = s.LastSeen
	}
	return out
}

// --- vault ------------------------------------------------------------------

func cmdVault(ctx context.Context, cfg config, args []string) error {
	if len(args) == 0 {
		return errors.New("usage: vault list | vault create NAME | vault adopt NAME")
	}
	client, err := connect(ctx, cfg, 10*time.Second, false)
	if err != nil {
		return err
	}
	prov := newProvisioner(client, cfg.vaultsRoot, cfg.vaultsLocal)
	switch args[0] {
	case "list":
		vaults, err := prov.listVaults(ctx)
		if err != nil {
			return err
		}
		for _, v := range vaults {
			fmt.Printf("%-32s %14s   %s\n", v.Label, fileCount(v.Files), v.ID)
		}
		return nil
	case "create", "adopt":
		if len(args) != 2 {
			return fmt.Errorf("usage: vault %s NAME", args[0])
		}
		f, err := prov.createVault(ctx, args[1], args[0] == "adopt")
		if err != nil {
			return err
		}
		fmt.Printf("Vault %q ready at %s (%s)\n", f.Label, f.Path, f.ID)
		return nil
	default:
		return fmt.Errorf("unknown vault command %q", args[0])
	}
}

// --- pair (device side) -----------------------------------------------------

func cmdPair(ctx context.Context, cfg config, args []string) error {
	fs := flag.NewFlagSet("pair", flag.ContinueOnError)
	codeFlag := fs.String("code", "", "pairing code shown by the Hub")
	hubAddr := fs.String("hub", "", "hub address host:port (skips discovery)")
	vault := fs.String("vault", "", "vault to join on the Hub")
	create := fs.Bool("create", false, "create the vault on the Hub if it does not exist")
	path := fs.String("path", "", "local directory for the vault; accepts the Hub's share into it")
	name := fs.String("name", "", "name of this device as shown on the Hub")
	if err := fs.Parse(args); err != nil {
		return err
	}
	code, err := pairing.NormalizeCode(*codeFlag)
	if err != nil {
		return errors.New("--code must look like WORD-WORD-NN, exactly as the Hub printed it")
	}

	// Local Syncthing first: pairing without it has nothing to pair.
	local, det, err := waitForSyncthing(ctx, "", 5*time.Second, false, nil)
	if errors.Is(err, errSyncthingMigrating) {
		// It runs; it does not answer yet (decision 100).
		return fmt.Errorf("on this computer, %w", err)
	}
	if err != nil {
		return fmt.Errorf("no running Syncthing found on this computer (%w)", err)
	}
	myID, err := local.MyID(ctx)
	if err != nil {
		return err
	}
	deviceName := strings.TrimSpace(*name)
	if deviceName == "" {
		deviceName, _ = os.Hostname()
	}
	fmt.Printf("✓ Local Syncthing found (%s)\n", det.Source)

	candidates, err := hubCandidates(ctx, cfg.port, *hubAddr)
	if err != nil {
		return err
	}
	client, hello, err := handshakeChosenHub(ctx, candidates, code, func(hubs []discoveredHub) (int, error) {
		return chooseHubTTY(ctx, hubs)
	})
	if err != nil {
		return err
	}
	fmt.Printf("✓ Connected to %s\n", hello.HubName)

	chosen := strings.TrimSpace(*vault)
	if chosen == "" {
		chosen, *create, err = chooseVault(ctx, hello.Vaults)
		if err != nil {
			return err
		}
	}

	// The Hub must be a known device locally before its share can arrive.
	// Add it after the last question, so an interrupt at a prompt changes
	// nothing (#566).
	localProv := newProvisioner(local, "", "")
	if err := localProv.ensureDevice(ctx, hello.HubDeviceID, hello.HubName); err != nil {
		return fmt.Errorf("add the Hub to local Syncthing: %w", err)
	}
	var seq uint64 = 1
	reply, err := client.Provision(ctx, seq, myID, deviceName, chosen, *create)
	if err != nil {
		return err
	}
	if reply.Error != "" {
		return errors.New(reply.Error)
	}
	if reply.Provisioned == nil {
		return errors.New("the Hub did not share a vault")
	}
	fmt.Printf("✓ Hub shares vault %q with this device\n", reply.Provisioned.Label)

	if strings.TrimSpace(*path) == "" {
		fmt.Println()
		fmt.Println("Next: accept the shared folder in your Syncthing (it appears as a new share),")
		fmt.Println("or re-run with --path DIR to let this command accept it into DIR.")
		return nil
	}
	return acceptShareLocally(ctx, local, localProv, hello.HubDeviceID, myID, *reply.Provisioned, *path)
}

func hubCandidates(ctx context.Context, port int, explicit string) ([]discoveredHub, error) {
	if explicit != "" {
		if !strings.Contains(explicit, ":") {
			explicit = explicit + ":" + strconv.Itoa(port)
		}
		return []discoveredHub{{Address: explicit}}, nil
	}
	fmt.Print("  Looking for a Hub on this network… ")
	hubs, err := pairing.DiscoverHubs(ctx, port, 3*time.Second)
	if err != nil {
		fmt.Println()
		return nil, err
	}
	if len(hubs) == 0 {
		fmt.Println("none")
		return nil, errors.New("no Hub answered. Device and Hub must be on the same network for pairing; if they are, pass --hub HOST:PORT")
	}
	fmt.Printf("%d found\n", len(hubs))
	return hubs, nil
}

// handshakeChosenHub runs the code against exactly one Hub: the only one that
// answered, or the one the user picks when several did (decision 045). A
// wrong code is a counted failure on the Hub that hears it — five lock the
// code — so the code is never tried on the other Hubs in turn (#204).
func handshakeChosenHub(ctx context.Context, candidates []discoveredHub, code string, choose func([]discoveredHub) (int, error)) (*pairing.Client, hubPayload, error) {
	hub, err := join.PickHub(candidates, choose)
	if err != nil {
		return nil, hubPayload{}, err
	}
	client := pairing.NewClient(hub.Address)
	hello, err := client.Handshake(ctx, code)
	if errors.Is(err, pairing.ErrCodeRejected) {
		return nil, hubPayload{}, errors.New("the Hub did not accept this code — check the code, or issue a new one with `vaultsync-hub code` on the Hub")
	}
	if err != nil {
		return nil, hubPayload{}, fmt.Errorf("hub at %s did not answer properly: %w", hub.Address, err)
	}
	// The name is printed and becomes the Hub's name in the local Syncthing.
	// It arrives cleaned (pairing.Client); one that cleans to nothing gets a
	// name here, because Syncthing fills an empty one with what the peer
	// announces, which nothing cleans.
	if hello.HubName == "" {
		hello.HubName = defaultHubName
	}
	return client, hello, nil
}

// errPairInterrupted: Ctrl-C or a termination signal while `pair` waited for
// an answer. The command's context ends on either (run).
var errPairInterrupted = errors.New("interrupted before pairing. Nothing was changed")

// errPairInputEnded: the input ended before Return, as Ctrl-D does. On a
// Windows console Ctrl-C can end the read too, before its signal ends ctx.
var errPairInputEnded = errors.New("the input ended before an answer. Nothing was changed")

// askLine prints prompt on out and reads one line from reader. It returns as
// soon as ctx ends — a read of the terminal does not look at ctx, so it waits
// in a goroutine (as device remove and the desktop agent's ask, #380).
func askLine(ctx context.Context, reader *bufio.Reader, out io.Writer, prompt string) (string, error) {
	if ctx.Err() != nil {
		return "", errPairInterrupted
	}
	fmt.Fprint(out, prompt)
	if ctx.Err() != nil {
		fmt.Fprintln(out)
		return "", errPairInterrupted
	}
	type answer struct {
		line string
		err  error
	}
	read := make(chan answer, 1)
	go func() {
		line, err := reader.ReadString('\n')
		read <- answer{line, err}
	}()
	select {
	case a := <-read:
		if ctx.Err() != nil {
			fmt.Fprintln(out)
			return "", errPairInterrupted
		}
		if a.err != nil {
			fmt.Fprintln(out)
			if errors.Is(a.err, io.EOF) {
				return "", errPairInputEnded
			}
			return "", fmt.Errorf("reading the answer: %w. Nothing was changed", a.err)
		}
		return a.line, nil
	case <-ctx.Done():
		// The terminal shows ^C after the prompt; the refusal starts on a
		// line of its own.
		fmt.Fprintln(out)
		return "", errPairInterrupted
	}
}

// chooseHubTTY asks on the terminal which of several Hubs printed the code.
// Without a terminal it picks none: `pair` then stops and asks for --hub.
func chooseHubTTY(ctx context.Context, hubs []discoveredHub) (int, error) {
	if ctx.Err() != nil {
		return 0, errPairInterrupted
	}
	in, err := openTTY()
	if err != nil {
		return 0, &join.SeveralHubsError{Hubs: hubs}
	}
	defer closeTTY(in)
	return chooseHubOn(ctx, in, os.Stdout, hubs)
}

// chooseHubOn lists the Hubs on out, each by its address first (join.HubRow),
// and reads the number of one from in.
func chooseHubOn(ctx context.Context, in io.Reader, out io.Writer, hubs []discoveredHub) (int, error) {
	if ctx.Err() != nil {
		return 0, errPairInterrupted
	}
	reader := bufio.NewReader(in)
	fmt.Fprintln(out)
	fmt.Fprintln(out, "Several Hubs answered:")
	for i, h := range hubs {
		name := h.Name
		if name == "" {
			name = "(unnamed Hub)"
		}
		fmt.Fprintf(out, "  %d) %s\n", i+1, join.HubRow(h.Address, name))
	}
	for {
		line, err := askLine(ctx, reader, out, "Which Hub printed your code? ")
		if err != nil {
			return 0, err
		}
		n, err := strconv.Atoi(strings.TrimSpace(line))
		if err != nil || n < 1 || n > len(hubs) {
			continue
		}
		return n - 1, nil
	}
}

// chooseVault asks interactively; returns (name, create).
func chooseVault(ctx context.Context, vaults []vaultInfo) (string, bool, error) {
	if ctx.Err() != nil {
		return "", false, errPairInterrupted
	}
	in, err := openTTY()
	if err != nil {
		return "", false, errors.New("no terminal available — pass --vault NAME (and --create for a new vault)")
	}
	defer closeTTY(in)
	return chooseVaultOn(ctx, in, os.Stdout, vaults)
}

// chooseVaultOn lists the vaults on out and reads the choice from in.
func chooseVaultOn(ctx context.Context, in io.Reader, out io.Writer, vaults []vaultInfo) (string, bool, error) {
	if ctx.Err() != nil {
		return "", false, errPairInterrupted
	}
	reader := bufio.NewReader(in)
	fmt.Fprintln(out)
	fmt.Fprintln(out, "Vaults on the Hub:")
	for i, v := range vaults {
		fmt.Fprintf(out, "  %d) %s  (%s)\n", i+1, v.Label, fileCount(v.Files))
	}
	fmt.Fprintf(out, "  %d) New vault\n", len(vaults)+1)
	for {
		line, err := askLine(ctx, reader, out, "Choice: ")
		if err != nil {
			return "", false, err
		}
		n, err := strconv.Atoi(strings.TrimSpace(line))
		if err != nil || n < 1 || n > len(vaults)+1 {
			continue
		}
		if n <= len(vaults) {
			return vaults[n-1].Label, false, nil
		}
		name, err := askLine(ctx, reader, out, "Name of the new vault: ")
		if err != nil {
			return "", false, err
		}
		if err := checkVaultName(name); err != nil {
			fmt.Fprintln(out, "  ", err)
			continue
		}
		return strings.TrimSpace(name), true, nil
	}
}

// openTTY opens the terminal a question is asked on. It is a variable so that
// a test can answer in its place.
var openTTY = func() (*os.File, error) {
	if runtime.GOOS == "windows" {
		return os.Stdin, nil
	}
	return os.OpenFile("/dev/tty", os.O_RDONLY, 0)
}

// closeTTY closes what openTTY opened — never standard input, which a later
// question in the same run still reads (Windows).
func closeTTY(f *os.File) {
	if f != os.Stdin {
		f.Close()
	}
}

// acceptShareLocally accepts the Hub's share into path under the device-side
// merge guard (join.AcceptShare): the path must be empty (or absent) unless
// the vault on the Hub is brand new, in which case existing local content
// becomes the first copy. Two non-empty sides never get merged here.
func acceptShareLocally(ctx context.Context, local *SyncthingClient, prov *provisioner, hubID, myID string, v vaultInfo, path string) error {
	return join.AcceptShare(ctx, join.Local{
		Client:   local,
		DirState: prov.dirState,
		Mkdir:    func(path string) error { _, err := prov.mkdir(path); return err },
		Reporter: join.TextReporter{W: os.Stdout},
	}, hubID, myID, v, path)
}

func passwordScalarForCode(code string) []byte {
	return pakePasswordScalar([]byte(code))
}

func servePairingHTTP(ctx context.Context, addr string, srv *pairingServer) error {
	return serveHTTP(ctx, addr, srv.handler())
}
