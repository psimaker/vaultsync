package main

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"log"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"syscall"
	"time"

	"github.com/psimaker/vaultsync/desktop/internal/control"
	"github.com/psimaker/vaultsync/hub/syncthing"
)

// The control socket (#176, decision 049): the running agent answers
// status, pause, resume and pair over HTTP on a unix socket in VaultSync's
// folder — for vaultsync status, pause and resume in a terminal, and for
// the menu-bar app. Same-user only: the folder is 0700 and the socket 0600.
// The agent decides nothing here that it would not decide for the terminal:
// a pairing over the socket is the flag flow, consent included.

// errNoAgent: no running agent answers on the control socket (the shared
// client's word, so the terminal and the menu-bar app read it alike).
var errNoAgent = control.ErrNoAgent

// errForeignSocket: the socket is served by another account.
var errForeignSocket = control.ErrForeignSocket

// The socket's answers are the shared package's types (internal/control/
// wire.go): the agent encodes them, the terminal and the menu-bar app
// decode them — one definition.
type (
	controlStatus = control.Status
	statusReport  = control.Report
	hubStatus     = control.Hub
	vaultStatus   = control.Vault
	waitingStatus = control.Waiting
	attemptStatus = control.Attempt
	pauseResponse = control.PauseResult
	pairRequest   = control.PairRequest
	pairResponse  = control.PairResult
	menuJSON      = control.Menu
	menuEntryJSON = control.MenuEntry
)

func menuToJSON(m vaultMenu) *menuJSON {
	conv := func(in []menuEntry) []menuEntryJSON {
		out := make([]menuEntryJSON, 0, len(in))
		for _, e := range in {
			j := menuEntryJSON{Label: e.label, Path: e.path, Note: e.note, Default: e.defaultPath, Name: e.hubName}
			if e.vault != nil {
				j.Vault = e.vault.ID
			}
			out = append(out, j)
		}
		return out
	}
	return &menuJSON{Local: conv(m.local), Hub: conv(m.hub), Already: conv(m.already), Unavailable: conv(m.unavailable), Note: m.registryNote}
}

// --- the agent's side -------------------------------------------------------

type controlServer struct {
	a    *app
	eng  engine
	logf func(string, ...any)
	// background: the engine belongs to the background service (run as the
	// service) rather than to a vaultsync run in a terminal; the remedies
	// status names differ. Fixed for the agent's lifetime.
	background bool
	// engineVersion is the Syncthing that runs: the pin, or the older engine
	// a run kept because the pin could not be installed (#267). Empty: the
	// pin.
	engineVersion string
	// rs is what the run's supervisor tells: until it has started its own
	// engine, no port is asked (client), and status says why (#419,
	// decision 086). Nil: no run supervises the engine here.
	rs *runState
	// ctx is the agent's lifetime: a pairing runs on it, not on the request
	// that asked for it, so a caller that goes away mid-way does not abort
	// an accept.
	ctx context.Context
	srv *http.Server
}

// controlRequestLimit bounds a request body; the flags of a pairing are a
// few hundred bytes.
const controlRequestLimit = 64 << 10

func (c *controlServer) handler() http.Handler {
	mux := http.NewServeMux()
	mux.HandleFunc("GET /v1/status", c.status)
	mux.HandleFunc("POST /v1/pause", func(w http.ResponseWriter, r *http.Request) { c.setPaused(w, r, true) })
	mux.HandleFunc("POST /v1/resume", func(w http.ResponseWriter, r *http.Request) { c.setPaused(w, r, false) })
	mux.HandleFunc("POST /v1/pair", c.pair)
	// Every answer says which build gives it — the 404 start asks for
	// included — so start and status learn which build runs from the run
	// itself, never from the file at its program's path (#416, decision
	// 093).
	build := c.a.mark()
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if build != "" {
			w.Header().Set(control.BuildHeader, build)
		}
		mux.ServeHTTP(w, r)
	})
}

// serve listens on the control socket and serves until stop is called. The
// engine lock must be held: a socket file found at the place belongs to an
// agent that is gone. It returns the path listened on. Only the user's
// own account is served: a connection from any other is closed unread.
func (c *controlServer) serve(ctx context.Context) (path string, stop func() error, err error) {
	fallback := socketFallbackDir(c.a.goos, c.a.getenv, os.Getuid(), os.Lstat)
	l, path, cleanup, err := listenControl(c.a.lay.Socket, fallback)
	if err != nil {
		return "", nil, err
	}
	if controlListenerHook != nil {
		controlListenerHook(l)
	}
	c.ctx = ctx
	// The server's own diagnostics — an accept that failed, a request it
	// could not read — name the socket's path: they go to a private file in
	// VaultSync's folder (0600, started over past 1 MiB), never to the
	// service log.
	f, err := openDiagLog(filepath.Join(c.a.lay.Base, "control-socket.log"))
	if err != nil {
		l.Close()
		return "", nil, errors.Join(err, cleanup())
	}
	diag := &diagLog{f: f}
	// A pairing takes minutes (discovery, the Hub, the wait for its share),
	// so the response may take that long; reading a request and holding an
	// idle connection may not.
	srv := &http.Server{
		Handler:           c.handler(),
		ReadHeaderTimeout: 10 * time.Second,
		ReadTimeout:       30 * time.Second,
		WriteTimeout:      15 * time.Minute,
		IdleTimeout:       2 * time.Minute,
		ErrorLog:          log.New(diag, "", log.LstdFlags),
	}
	c.srv = srv
	done := make(chan struct{})
	go func() {
		if err := srv.Serve(ownerOnly{Listener: l, diag: srv.ErrorLog}); err != nil && !errors.Is(err, http.ErrServerClosed) {
			// The engine goes on; status and the menu-bar app lose their
			// socket until the next start. The words stay in the folder.
			// The same record a start that could not make the socket
			// leaves: without it, the menu-bar app would read "nobody
			// answers" as "not running" while the engine syncs on. Written
			// once the run has started its engine (runState.socketFailed).
			c.rs.socketFailed(c.logf, c.a.lay, fmt.Errorf("the control socket stopped serving: %w", err))
			fmt.Fprintf(diag, "%s serve: %v\n", time.Now().Format(time.RFC3339), err)
		}
		close(done)
	}()
	// stop takes the socket down and says when it could not: a socket left
	// behind is a place that stays recorded as served — and diagnostics
	// that could not be written are said too. What it says goes to the
	// service log here as well, in its own words: the error it returns is
	// summarized by kind at the service boundary, and the file that keeps
	// the full words may be the very thing that could not be written.
	stop = func() error {
		sctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
		defer cancel()
		_ = srv.Shutdown(sctx)
		_ = srv.Close()
		<-done
		cerr := cleanup()
		if cerr != nil {
			// Fixed words and the cause's kind only: the socket's path may lie
			// outside the places redactPaths knows (a runtime directory).
			c.logf("control socket: it could not be taken down on the way out — %s", serviceSummary(cerr))
		}
		derr := diag.close()
		if derr != nil {
			c.logf("control socket: %s", derr) // path-free by construction
		}
		return errors.Join(cerr, derr)
	}
	return path, stop, nil
}

// controlListenerHook sees the socket's listener once it listens; a test
// closes it to end the serving from underneath.
var controlListenerHook func(net.Listener)

// openDiagLog opens the socket's private diagnostic file; a variable so a
// test can hand out one that takes no write.
var openDiagLog = openStderrLog

// diagLog is the socket's private diagnostic file. A log.Logger says
// nothing about a write that failed, so the file keeps the first failure
// itself, and close reports it — without a path, as the service log is
// read by others.
type diagLog struct {
	f   *os.File
	mu  sync.Mutex
	err error
}

func (d *diagLog) Write(p []byte) (int, error) {
	n, err := d.f.Write(p)
	if err != nil {
		d.mu.Lock()
		if d.err == nil {
			d.err = err
		}
		d.mu.Unlock()
	}
	return n, err
}

func (d *diagLog) close() error {
	d.mu.Lock()
	werr := d.err
	d.mu.Unlock()
	cerr := d.f.Close()
	if werr == nil && cerr == nil {
		return nil
	}
	// Each failure summarized on its own: a summary of both together would
	// name only the first.
	var said []string
	if werr != nil {
		said = append(said, "writing: "+serviceSummary(werr))
	}
	if cerr != nil {
		said = append(said, "closing: "+serviceSummary(cerr))
	}
	return fmt.Errorf("the control socket's diagnostics could not all be kept in control-socket.log — %s", strings.Join(said, "; "))
}

// listenControl listens at path — or, when VaultSync's folder lies too deep
// for a socket address, in a folder of our own under fallbackDir (the
// user's own place, see socketFallbackDir; empty: no fallback). cleanup
// removes what was made and reports what it could not: the socket, and
// the folder only when nothing else is in it — never anything inside it
// (a vault placed there by hand would be a vault; pairing refuses the
// folder, see pairSession.reserved). When the fallback fails too, both
// errors are reported.
func listenControl(path, fallbackDir string) (l net.Listener, at string, cleanup func() error, err error) {
	l, err = listenUnix(path)
	if err == nil {
		return l, path, func() error { return removeSocket(path) }, nil
	}
	if errors.Is(err, errSocketLeftBehind) {
		// A socket that stays behind at the usual place is not to be hidden
		// by a fallback that works: it is reported, and the agent runs
		// without a socket.
		return nil, "", nil, err
	}
	if fallbackDir == "" {
		return nil, "", nil, &noFallbackDirError{cause: err}
	}
	dir, derr := os.MkdirTemp(fallbackDir, "vaultsync-")
	if derr != nil {
		return nil, "", nil, errors.Join(err, fmt.Errorf("fallback: %w", derr))
	}
	at = filepath.Join(dir, "agent.sock")
	l, lerr := listenUnix(at)
	if lerr != nil {
		// Each of the fallback's causes wrapped on its own, so that none
		// hides behind another when they are listed.
		all := []error{err}
		for _, c := range eachCause(lerr) {
			all = append(all, fmt.Errorf("fallback: %w", c))
		}
		return nil, "", nil, errors.Join(append(all, removeSocketDir(dir))...)
	}
	return l, at, func() error {
		if err := removeSocket(at); err != nil {
			return err
		}
		return removeSocketDir(dir)
	}, nil
}

// removeEntry removes one file or empty folder; a variable so a test can
// make a removal fail.
var removeEntry = os.Remove

// removeSocket takes the socket file away; one that is already gone is
// no failure.
func removeSocket(path string) error {
	if err := removeEntry(path); err != nil && !errors.Is(err, fs.ErrNotExist) {
		return &socketLeftBehindError{cause: err}
	}
	return nil
}

// removeSocketDir takes the socket's own folder away — only when it is
// empty: one that holds something else is left as it is, on purpose, and
// one already gone is no failure.
func removeSocketDir(dir string) error {
	if err := removeEntry(dir); err != nil && !errors.Is(err, fs.ErrNotExist) && !errors.Is(err, syscall.ENOTEMPTY) && !errors.Is(err, syscall.EEXIST) {
		return fmt.Errorf("the socket's folder could not be removed: %w", err)
	}
	return nil
}

// listenUnix listens on a fresh socket at path, owner-only. A socket that
// could not be made owner-only is taken down again; one that then stays
// behind is reported as such (errSocketLeftBehind), so that no fallback
// hides it.
func listenUnix(path string) (net.Listener, error) {
	if fi, err := os.Lstat(path); err == nil {
		if fi.Mode()&os.ModeSocket == 0 {
			return nil, &notASocketError{path: path}
		}
		if err := removeEntry(path); err != nil {
			return nil, err
		}
	}
	l, err := net.Listen("unix", path)
	if err != nil {
		return nil, err
	}
	if err := chmodEntry(path, 0o600); err != nil {
		// Close would unlink the socket and say nothing when it could not;
		// the removal is done and checked here.
		if ul, ok := l.(*net.UnixListener); ok {
			ul.SetUnlinkOnClose(false)
		}
		l.Close()
		return nil, errors.Join(fmt.Errorf("the control socket could not be made owner-only: %w", err), removeSocket(path))
	}
	return l, nil
}

// chmodEntry sets a file's mode; a variable so a test can make it fail.
var chmodEntry = os.Chmod

// errSocketLeftBehind: a socket that should have been removed stays; the
// error carrying it is a socketLeftBehindError (errors.Is matches both).
var errSocketLeftBehind = errors.New("the control socket could not be removed")

type socketLeftBehindError struct{ cause error }

func (e *socketLeftBehindError) Error() string {
	return errSocketLeftBehind.Error() + ": " + e.cause.Error()
}
func (e *socketLeftBehindError) Unwrap() error        { return e.cause }
func (e *socketLeftBehindError) Is(target error) bool { return target == errSocketLeftBehind }
func (e *socketLeftBehindError) Summary() string {
	return "the control socket could not be removed — " + serviceSummary(e.cause)
}

// notASocketError: something else sits at the socket's place.
type notASocketError struct{ path string }

func (e *notASocketError) Error() string { return e.path + " exists and is not a socket" }
func (e *notASocketError) Summary() string {
	return "something that is not a socket sits at the control socket's place"
}

// noFallbackDirError: the usual place is too deep for a socket address and
// there is no folder of the user's own to fall back into.
type noFallbackDirError struct{ cause error }

func (e *noFallbackDirError) Error() string {
	return e.cause.Error() + " (and no folder of the user's own to fall back into)"
}
func (e *noFallbackDirError) Unwrap() error { return e.cause }
func (e *noFallbackDirError) Summary() string {
	return serviceSummary(e.cause) + ", and there is no folder of the user's own to fall back into"
}

// ownerOnly is a listener that hands on only connections from the user's
// own account; the kernel says whose a connection is. Any other is closed
// before a byte of it is read.
type ownerOnly struct {
	net.Listener
	diag *log.Logger
}

func (o ownerOnly) Accept() (net.Conn, error) {
	for {
		conn, err := o.Listener.Accept()
		if err != nil {
			return nil, err
		}
		uc, ok := conn.(*net.UnixConn)
		if !ok {
			conn.Close()
			continue
		}
		uid, err := peerUIDOf(uc)
		if err != nil || uid != os.Getuid() {
			if o.diag != nil {
				o.diag.Printf("control socket: a connection from another account (uid %d, %v) was closed", uid, err)
			}
			conn.Close()
			continue
		}
		return conn, nil
	}
}

// peerUIDOf tells whose a unix socket connection is — the shared client's
// reading, so a test's pretence (control.PeerUIDHook) holds on both ends.
func peerUIDOf(c *net.UnixConn) (int, error) {
	return control.PeerUID(c)
}

// errEngineNotStarted: the run has not started its own engine yet, so no
// port is asked (#419, decision 086).
var errEngineNotStarted = errors.New("the sync engine is not ready yet: VaultSync is still starting it")

// errNoRun: no vaultsync run holds the engine lock, so no run of
// VaultSync's has started an engine to ask: setup's wait for the service it
// started, before that service's run is there, or one that never came up.
var errNoRun = errors.New("the sync engine is not running: no vaultsync run has started it yet")

// errEnginePortMoved: agent.json records another port than the one a wait
// for the engine was about to ask — a run moved it meanwhile (#419). The
// command can simply be run again.
var errEnginePortMoved = errors.New("the sync engine moved to another local port")

// errEarlierEngine: the run waits for an engine an earlier run left behind
// to end before it starts its own (#419, decision 086).
var errEarlierEngine = errors.New("the sync engine is not ready yet: an engine an earlier vaultsync run left behind still holds the engine's folder, and VaultSync starts its own once that one has ended")

// notReadyAnswer is what the socket answers a request it refuses before
// the run's own engine was started: nothing was done, and it may be asked
// again shortly.
func notReadyAnswer(err error) error {
	return fmt.Errorf("%w — try again shortly; nothing was changed", err)
}

// client is the run's engine's REST client — none before the run has
// started its own engine: until then the recorded port is no engine this
// run knows of, and nothing is asked there (#419, decision 086).
func (c *controlServer) client() (*syncthing.Client, error) {
	switch {
	case c.rs.waitsForAnEarlierEngine():
		return nil, errEarlierEngine
	case !c.rs.engineStarted():
		return nil, errEngineNotStarted
	}
	st, err := loadState(c.a.lay.State)
	if err != nil {
		return nil, err
	}
	return c.eng.client(st)
}

// notReady says whether err is client's refusal before the run's own
// engine was started: a request may simply be made again shortly.
func notReady(err error) bool {
	return errors.Is(err, errEngineNotStarted) || errors.Is(err, errEarlierEngine)
}

func (c *controlServer) status(w http.ResponseWriter, r *http.Request) {
	cs, err := c.currentStatus(r.Context())
	if err != nil {
		fail(w, http.StatusInternalServerError, err)
		return
	}
	writeJSON(w, http.StatusOK, cs)
}

func (c *controlServer) currentStatus(ctx context.Context) (controlStatus, error) {
	running := c.engineVersion
	if running == "" {
		running = syncthingVersion
	}
	cs := controlStatus{Version: version, Syncthing: strings.TrimPrefix(running, "v"), Engine: "starting", Report: emptyReport()}
	switch {
	case c.rs.waitsForAnEarlierEngine():
		// An engine an earlier run left behind holds the engine's folder:
		// said without asking anything, and with no report on the vaults
		// (#419, decision 086). Which Syncthing it is, this agent did not
		// start and does not know.
		cs.EarlierRun, cs.Syncthing = true, ""
		return cs, nil
	case !c.rs.engineStarted():
		// The run has not started its engine yet: starting, nothing asked.
		// Whether an engine an earlier run left syncs the vaults, it has not
		// looked yet: not known, as status says with no agent answering.
		cs.Report = c.a.notKnownReport()
		return cs, nil
	}
	client, err := c.client()
	if err != nil {
		return cs, err
	}
	pctx, cancel := context.WithTimeout(ctx, 3*time.Second)
	err = client.Ping(pctx)
	cancel()
	switch {
	case err == nil:
	case nobodyListens(err):
		// Nobody listens on the engine's port: it is on its way up, or the
		// supervisor is starting it again. Anything else — a refused probe,
		// no answer in time — says nothing about syncing and is reported.
		cs.Report = c.a.offlineReport()
		return cs, nil
	default:
		return cs, fmt.Errorf("the sync engine does not answer: %w", err)
	}
	rep, err := c.a.report(ctx, client, c.background)
	if err != nil {
		return cs, err
	}
	cs.Engine = "running"
	cs.Report = rep
	return cs, nil
}

// setPaused pauses or resumes every Hub this engine knows: the connections
// stop, nothing new arrives or leaves — the folders and their settings are
// untouched, and work the engine had already taken in (an index it holds,
// a change received before the pause) may still be applied, which status
// shows. The engine keeps a paused device paused across its restarts. The
// PATCH goes out even for a device that already reads as paused: the
// engine applies a change before it saves it, so a save that failed leaves
// the device paused in memory only — a retry must persist it. It takes the
// pairing lock: a pairing adds a Hub, and the two must not interleave — a
// pairing sees the pause, or the pause waits for the pairing.
func (c *controlServer) setPaused(w http.ResponseWriter, r *http.Request, paused bool) {
	unlock, err := lockFile(filepath.Join(c.a.lay.Base, "pair.lock"))
	if errors.Is(err, ErrEngineRunning) {
		fail(w, http.StatusConflict, errors.New("a pairing is running on this computer — wait for it to finish, then try again"))
		return
	}
	if err != nil {
		fail(w, http.StatusInternalServerError, err)
		return
	}
	defer unlock()
	client, err := c.client()
	if notReady(err) {
		fail(w, http.StatusServiceUnavailable, notReadyAnswer(err))
		return
	}
	if err != nil {
		fail(w, http.StatusInternalServerError, err)
		return
	}
	ctx := r.Context()
	myID, err := client.MyID(ctx)
	if err != nil {
		fail(w, http.StatusServiceUnavailable, fmt.Errorf("the sync engine does not answer: %w", err))
		return
	}
	devices, err := client.Devices(ctx)
	if err != nil {
		fail(w, http.StatusServiceUnavailable, fmt.Errorf("the sync engine does not answer: %w", err))
		return
	}
	res := pauseResponse{Paused: paused}
	for _, d := range devices {
		if d.DeviceID == myID {
			continue
		}
		res.Hubs++
		if err := client.PatchDevice(ctx, d.DeviceID, map[string]any{"paused": paused}); err != nil {
			fail(w, http.StatusServiceUnavailable, fmt.Errorf("the sync engine did not take the change: %w", err))
			return
		}
	}
	writeJSON(w, http.StatusOK, res)
}

// pair runs vaultsync pair's flag flow in the agent: no terminal, so every
// decision the flags did not make is refused with the flag to pass — and
// with the menu, so the caller can choose and ask again (the code stays
// valid until the Hub expires it; only wrong codes lock it). The flow
// itself refuses while syncing is paused, for the terminal and the socket
// alike.
func (c *controlServer) pair(w http.ResponseWriter, r *http.Request) {
	var req pairRequest
	if err := readJSON(r.Body, &req); err != nil {
		fail(w, http.StatusBadRequest, fmt.Errorf("bad request: %w", err))
		return
	}
	if req.Yes && req.Folder == "" {
		// A yes on the socket answers a question about one folder, which
		// the question named by its identity; without it, the yes could
		// be taken for whatever folder stands at the path now.
		fail(w, http.StatusBadRequest, errors.New("bad request: a yes names the folder it was given for (folder)"))
		return
	}
	client, err := c.client()
	if notReady(err) {
		fail(w, http.StatusServiceUnavailable, notReadyAnswer(err))
		return
	}
	if err != nil {
		fail(w, http.StatusInternalServerError, err)
		return
	}
	resp := pairResponse{}
	var out bytes.Buffer
	opts := pairOptions{code: req.Code, hub: req.Hub, vault: req.Vault, create: req.Create, path: req.Path, yes: req.Yes, name: req.Name, folder: req.Folder}
	s, err := c.a.pairWith(c.ctx, &term{out: &out}, opts, client, pairOrigin{background: c.background, service: true})
	resp.Output = out.String()
	if s != nil && s.menu != nil {
		resp.Menu = menuToJSON(*s.menu)
	}
	var ref *refusal
	switch {
	case err == nil:
		resp.OK = true
	case errors.Is(err, errPairingBusy):
		fail(w, http.StatusConflict, err)
		return
	case errors.As(err, &ref):
		resp.Refusal = redactPaths(ref.msg)
		resp.Needs = ref.needs
		resp.Consent = redactPaths(ref.consent)
		resp.Folder = ref.folder
		resp.Hubs = ref.hubs
	default:
		fail(w, http.StatusInternalServerError, errors.New(redactPaths(err.Error())))
		return
	}
	writeJSON(w, http.StatusOK, resp)
}

// nobodyListens: the connect to the engine's loopback port found no
// server — refused, or reset during the connect itself, which is what a
// listener that closes before accepting leaves behind (the supervisor's
// own port check is such a listener for a moment). Only the dial counts:
// a connection that was made and then reset, or failed to read or write,
// is a server that failed, and says nothing about whether it listens.
func nobodyListens(err error) bool {
	var ne *net.OpError
	if !errors.As(err, &ne) || ne.Op != "dial" {
		return false
	}
	return errors.Is(err, syscall.ECONNREFUSED) || errors.Is(err, syscall.ECONNRESET)
}

// pausedHere: every Hub this engine knows is paused (and there is one).
func pausedHere(ctx context.Context, c *syncthing.Client) (bool, error) {
	myID, err := c.MyID(ctx)
	if err != nil {
		return false, err
	}
	devices, err := c.Devices(ctx)
	if err != nil {
		return false, err
	}
	hubs, paused := 0, 0
	for _, d := range devices {
		if d.DeviceID == myID {
			continue
		}
		hubs++
		if d.Paused {
			paused++
		}
	}
	return hubs > 0 && paused == hubs, nil
}

// readJSON reads one JSON document of at most controlRequestLimit bytes:
// anything longer, and anything after the document, is refused before a
// handler acts on it.
func readJSON(body io.Reader, v any) error {
	data, err := io.ReadAll(io.LimitReader(body, controlRequestLimit+1))
	if err != nil {
		return err
	}
	if len(data) > controlRequestLimit {
		return fmt.Errorf("the request is larger than %d bytes", controlRequestLimit)
	}
	dec := json.NewDecoder(bytes.NewReader(data))
	if err := dec.Decode(v); err != nil {
		return err
	}
	if _, err := dec.Token(); err != io.EOF {
		return errors.New("the request holds more than one JSON document")
	}
	return nil
}

func fail(w http.ResponseWriter, code int, err error) {
	writeJSON(w, code, map[string]string{"error": err.Error()})
}

func writeJSON(w http.ResponseWriter, code int, v any) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(code)
	_ = json.NewEncoder(w).Encode(v)
}

// --- the terminal's side ----------------------------------------------------

// newControlClient is the terminal's side of the socket: the shared
// client, for which a 404 — something answering, but not this API — is
// an agent too old to ask, so the engine is asked instead (errNoAgent).
func newControlClient(path string) *control.Client {
	return control.New(path, errNoAgent)
}

// controlClient reaches the running agent: on the socket agent.json
// records, else at the socket's usual place.
func (a *app) controlClient(st agentState) *control.Client {
	path := st.ControlSocket
	if path == "" {
		path = a.lay.Socket
	}
	return newControlClient(path)
}

// How long start waits for the agent of the run it started, or left alone,
// to answer: startAnswerLooks looks, startAnswerEvery apart (about 10 s),
// each ask with startAskTimeout. An ask that gets no answer in its time
// ends the wait, so one wait lasts at most about 20 s (39 quick misses,
// then one silent ask); decision 085's guard may wait once more. A run of
// this build answers within a second of its start where its engine is
// installed. Variables for the tests.
var (
	startAnswerLooks = 40
	startAnswerEvery = 250 * time.Millisecond
	startAskTimeout  = 10 * time.Second
)

// startAskPath is what start asks the agent for: a path no agent of
// VaultSync's serves, so the agent's own HTTP server answers it — with a
// 404 — without a word to the engine. GET /v1/status asks the engine
// first: right after a start it took up to 8 s on a macOS VM with two
// cores, where this took at most 1.3 s, and beside desktop-v0.2.0 start got
// no answer to it within startAskTimeout while its socket was there (#290).
const startAskPath = "/v1/"

// errAgentAnswered is the agent's 404 for startAskPath: its answer.
var errAgentAnswered = errors.New("the running agent answered")

// agentAnswers waits for an agent to answer on the control socket — at the
// place agent.json records at each look, which a run writes as it comes up.
// Any answer counts: what it says about syncing is status's to tell. An
// ask that gets no answer in its time ends the wait: something takes the
// request and says nothing, and a second ask would only double the wait
// (the menu-bar app does the same since #288). It returns the answer's
// build mark too (control.BuildHeader; "" where it sent none).
func (a *app) agentAnswers() (answered bool, build string) {
	for i := 0; i < startAnswerLooks; i++ {
		if i > 0 {
			a.svc.wait(startAnswerEvery)
		}
		answered, timedOut, build := a.askAgent(context.Background(), startAskTimeout)
		if answered {
			return true, build
		}
		if timedOut {
			return false, ""
		}
	}
	return false, ""
}

// askAgent asks the agent once for startAskPath — at the place agent.json
// records now — and says whether it answered, whether the ask ran out of
// time instead, and the build mark it answered with. It ends with parent,
// and after timeout at the latest.
func (a *app) askAgent(parent context.Context, timeout time.Duration) (answered, timedOut bool, build string) {
	path := a.lay.Socket
	if st, err := loadState(a.lay.State); err == nil && st.ControlSocket != "" {
		path = st.ControlSocket
	}
	ctx, cancel := context.WithTimeout(parent, timeout)
	defer cancel()
	build, err := control.New(path, errAgentAnswered).Ask(ctx, http.MethodGet, startAskPath, nil, nil)
	var said *control.AnswerError
	switch {
	case err == nil, errors.Is(err, errAgentAnswered), errors.As(err, &said):
		return true, false, build
	}
	return false, ctx.Err() != nil, ""
}

// runningBuild is what an agent's answer says of the build the background
// service runs, held against this one's mark (decision 093).
type runningBuild int

const (
	buildNotKnown runningBuild = iota // no answer, or neither build has a mark
	buildThis                         // the answer carries this build's mark
	buildAnother                      // another mark, or none beside this build's
)

// runningBuildOf: an answer with this build's mark comes from this build;
// one with another mark, or with none where this build has one, from
// another — every build that has a mark says it on every answer. Without
// an answer, or with no mark on either side, it is not known.
func (a *app) runningBuildOf(answered bool, build string) runningBuild {
	switch {
	case !answered || (a.mark() == "" && build == ""):
		return buildNotKnown
	case build == a.mark():
		return buildThis
	default:
		return buildAnother
	}
}

// serviceSaysThisBuild: the background service's agent, asked once, says it
// runs this very build. No answer, or no mark, is not this build.
func (a *app) serviceSaysThisBuild(ctx context.Context) bool {
	answered, _, build := a.askAgent(ctx, serviceBuildAskTimeout)
	return a.runningBuildOf(answered, build) == buildThis
}

// serviceBuildAskTimeout bounds status's one ask for the service's build:
// an agent that is up answers it at once, without a word to the engine.
var serviceBuildAskTimeout = 3 * time.Second

// logSocketError says in the service's log that there is no control socket
// — without the error's words, which name paths (the log is read by
// others; the folder is not) — and keeps the words in VaultSync's folder.
func logSocketError(logf func(string, ...any), lay layout, err error) {
	sayNoSocket(logf, err)
	recordSocketError(logf, lay, err)
}

// sayNoSocket is logSocketError's lines in the service's log.
func sayNoSocket(logf func(string, ...any), err error) {
	sayNoSocketThen(logf, err, "vaultsync status reads the engine directly")
}

// sayNoSocketThen is sayNoSocket with then, what vaultsync status does
// without the socket: a run that has not started its engine yet is said to
// be starting, and nothing is read (runState.socketFailed, #419).
func sayNoSocketThen(logf func(string, ...any), err error, then string) {
	// Every cause on its own line: a summary of several at once names only
	// the first, and the file with the full words may be unwritable.
	causes := eachCause(err)
	logf("no control socket — %s; %s", serviceSummary(causes[0]), then)
	for _, c := range causes[1:] {
		logf("no control socket — also: %s", serviceSummary(c))
	}
}

// recordSocketError is logSocketError's record in VaultSync's folder,
// control-socket-error.txt, and the line that says where it is.
func recordSocketError(logf func(string, ...any), lay layout, err error) {
	if werr := writeFileAtomic(lay.SocketErrorFile(), []byte(err.Error()+"\n"), 0o600); werr != nil {
		logf("no control socket — the details could not be written to control-socket-error.txt: %s", serviceSummary(werr))
		return
	}
	logf("no control socket — details in control-socket-error.txt")
}

// eachCause lists the errors an errors.Join put together, in order, also
// when the join sits behind a wrapper that adds words; any other error is
// its own single cause.
func eachCause(err error) []error {
	if j, ok := err.(interface{ Unwrap() []error }); ok {
		var out []error
		for _, e := range j.Unwrap() {
			out = append(out, eachCause(e)...)
		}
		if len(out) > 0 {
			return out
		}
	}
	if inner := errors.Unwrap(err); inner != nil {
		if _, multi := inner.(interface{ Unwrap() []error }); multi {
			return eachCause(inner)
		}
	}
	return []error{err}
}

// noAgentForPause: no agent answers on the socket — which does not prove
// that the engine is stopped. An agent without a control socket (an older
// VaultSync, or a socket that could not be made) runs it all the same, so
// the engine is asked where a lock says an engine of VaultSync's may run
// (#413), and the refusal says what is known: it runs and was not paused;
// no lock is held or nobody listens on its port, so nothing syncs; or
// neither could be told, so syncing may continue.
func (a *app) noAgentForPause(ctx context.Context, st agentState, pause bool) error {
	if st.GUIPort == 0 {
		return refuse("VaultSync is not set up on this computer yet. Run vaultsync setup.")
	}
	client, err := a.engine().client(st)
	if errors.Is(err, fs.ErrNotExist) {
		// No config.xml: nothing was ever set up. Any other failure to
		// read it is not that, and is reported below.
		return refuse("VaultSync is not set up on this computer yet. Run vaultsync setup.")
	}
	nothingSyncs := func() error {
		if pause {
			return refuse("%s — nothing syncs while it is not running, so there is nothing to pause. See vaultsync status.", errNoAgent)
		}
		return refuse("%s. vaultsync start resumes the background service.", errNoAgent)
	}
	if err == nil {
		// The engine's port is asked only while a lock says an engine of
		// VaultSync's may run, and then the one agent.json records now,
		// both read under state.lock (#413, #419). Neither lock held:
		// nothing syncs. A lock that cannot be looked at, a record that
		// cannot be read or names no port, is not known either way: never
		// the port read before.
		var look engineLook
		switch look, err = lookAtTheEngine(ctx, a.lay); {
		case err != nil:
		case !look.may:
			return nothingSyncs()
		case look.starting:
			// A run holds the engine lock and its agent does not answer
			// yet: it is on its way up, and no port is asked (#419,
			// decision 086).
			if pause {
				return refuse("VaultSync is still starting its sync engine, and nothing was paused. Try again in a moment; vaultsync status says more.")
			}
			return refuse("VaultSync is still starting its sync engine, and nothing was resumed. Try again in a moment; vaultsync status says more.")
		default:
			client, err = a.engine().client(look.st)
		}
	}
	if err == nil {
		pctx, cancel := context.WithTimeout(ctx, 3*time.Second)
		err = client.Ping(pctx)
		cancel()
	}
	switch {
	case err == nil:
		why := "The sync engine runs, but the VaultSync agent that controls it does not answer (an older VaultSync, or no control socket — see control-socket-error.txt in VaultSync's folder)"
		if pause {
			return refuse("%s: syncing could not be paused and continues. vaultsync stop stops the background service.", why)
		}
		return refuse("%s: VaultSync cannot tell whether syncing is paused, and could not resume it.", why)
	case nobodyListens(err):
		// Nobody listens on the engine's port: the one positive sign that
		// nothing syncs.
		return nothingSyncs()
	}
	// Refused, timed out, a lock that cannot be looked at, or the engine's
	// config could not be read: not known either way.
	cause := redactPaths(err.Error())
	var le *lockLookError
	if errors.As(err, &le) {
		cause = a.lockLookNote(err)
	}
	return refuse("VaultSync could not confirm whether the sync engine runs (%s), and no agent answers on the control socket: syncing may continue, and nothing was changed. See vaultsync status; vaultsync stop stops the background service.", cause)
}

// --- pause / resume from the terminal ----------------------------------------

func (a *app) pauseSync(ctx context.Context, pause bool) error {
	command := "resume"
	if pause {
		command = "pause"
	}
	st, loadErr := loadState(a.lay.State)
	// A build older than the one set up here pauses and resumes through a
	// running agent, which does the pausing and writes what it writes; this
	// program writes nothing. Where no agent answers, it refuses: it would
	// read agent.json and ask the engine itself (decision 091).
	older := olderThanSetUp(st, loadErr)
	var client *control.Client
	switch {
	case older && loadErr != nil:
		// A newer format: the agent is asked only where the place of its
		// socket reads in this build's shape — the recorded place, or the
		// layout's own where none is recorded — as the menu-bar app reads
		// it (control.SocketPath). Nowhere else.
		path, err := control.SocketPath(a.lay)
		if err != nil {
			return a.olderRefusal(command, nil, st, loadErr)
		}
		client = newControlClient(path)
	case loadErr != nil:
		return loadErr
	case st.GUIPort == 0:
		return refuse("VaultSync is not set up on this computer yet. Run vaultsync setup.")
	default:
		client = a.controlClient(st)
	}
	ctx, cancel := context.WithTimeout(ctx, 15*time.Second)
	defer cancel()
	res, err := client.SetPaused(ctx, pause)
	switch {
	case errors.Is(err, errNoAgent) && older:
		return a.olderRefusal(command, nil, st, loadErr)
	case errors.Is(err, errNoAgent):
		return a.noAgentForPause(ctx, st, pause)
	case err != nil:
		return err
	case res.Hubs == 0 && pause:
		return refuse("No Hub is paired with this computer yet, so there is nothing to pause. Run vaultsync pair.")
	case res.Hubs == 0:
		return refuse("No Hub is paired with this computer yet, so there is nothing to resume. Run vaultsync pair.")
	case pause:
		fmt.Fprintln(a.out, "✓ Syncing is paused on this computer: the connections to your Hub are off until you run vaultsync resume. Changes the engine had already received may still be applied for a moment; vaultsync status shows what is still in progress.")
	default:
		fmt.Fprintln(a.out, "✓ Syncing resumed on this computer.")
	}
	return nil
}
