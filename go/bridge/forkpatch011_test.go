package bridge

import (
	"bytes"
	"context"
	"crypto/sha256"
	"crypto/tls"
	"errors"
	"go/ast"
	"go/format"
	"go/parser"
	"go/token"
	"net"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"testing"
	"time"

	"github.com/syncthing/syncthing/lib/config"
	"github.com/syncthing/syncthing/lib/fs"
	"github.com/syncthing/syncthing/lib/protocol"
	"github.com/syncthing/syncthing/lib/tlsutil"
)

// Fork patch 011 carries upstream commit 604b5e16 (Syncthing 2.2.0): a
// buffer taken from Syncthing's buffer pool is cleared over its whole
// capacity, and a request is answered with only the bytes read.

// The buffer put back is judged only when the pool hands that same buffer
// back, so a pool that never does fails the test instead of passing it. It
// is put back shorter than its capacity, as an answer of fewer bytes is.
func TestForkPatch011_APooledBufferIsClearedBeforeReuse(t *testing.T) {
	const size = protocol.MinBlockSize
	buf := protocol.BufferPool.Get(size)
	for try := 1; try <= 10000; try++ {
		full := buf[:cap(buf)]
		for i := range full {
			full[i] = 0xa5
		}
		protocol.BufferPool.Put(buf[:size/4])
		again := protocol.BufferPool.Get(size)
		if &again[:cap(again)][0] != &full[0] {
			// Another buffer: go on with it, so that none is put back twice.
			buf = again
			continue
		}
		for i, b := range again[:cap(again)] {
			if b != 0 {
				t.Fatalf("byte %d of %d in a buffer taken from the pool is %#x, want 0", i, cap(again), b)
			}
		}
		protocol.BufferPool.Put(again)
		t.Logf("the pool handed the buffer back at try %d", try)
		return
	}
	t.Fatal("the pool did not hand the buffer back in 10000 tries, so the test could not judge it")
}

// A request is answered with the bytes the file holds from its offset and no
// more, also when it asks for more, with or without the hash of those bytes,
// and also when it asks for a temporary file that is shorter than the
// request. Each case first requests a full block of another file.
func TestForkPatch011_ARequestPastAFilesEndReturnsOnlyItsBytes(t *testing.T) {
	if testing.Short() {
		t.Skip("starts the engine")
	}
	r := startForkPatch011Requester(t)

	block := bytes.Repeat([]byte("0123456789abcdef"), protocol.MinBlockSize/16)
	note := []byte("# A short note\n\nIt holds fewer bytes than a block.\n")
	r.write(t, "block.md", block)
	r.write(t, "note.md", note)
	// A download of note.md in progress, longer than note.md is.
	r.write(t, fs.TempName("note.md"), bytes.Repeat([]byte("t"), 3*len(note)))
	blockHash := sha256.Sum256(block)
	blockRequest := protocol.Request{Name: "block.md", Size: len(block), Hash: blockHash[:]}
	r.waitServed(t, blockRequest, block)

	noteHash := sha256.Sum256(note)
	for _, c := range []struct {
		name string
		req  protocol.Request
	}{
		{"the note's own size", protocol.Request{Name: "note.md", Size: len(note), Hash: noteHash[:]}},
		{"a block without a hash", protocol.Request{Name: "note.md", Size: protocol.MinBlockSize}},
		{"a block with the hash of the note", protocol.Request{Name: "note.md", Size: protocol.MinBlockSize, Hash: noteHash[:]}},
		{"a block from the temporary file", protocol.Request{Name: "note.md", Size: protocol.MinBlockSize, FromTemporary: true}},
	} {
		t.Run(c.name, func(t *testing.T) {
			if got := r.request(t, blockRequest); !bytes.Equal(got, block) {
				t.Fatalf("a request for block.md returned %d bytes, want the file's %d", len(got), len(block))
			}
			if got := r.request(t, c.req); !bytes.Equal(got, note) {
				t.Fatalf("a request for %d bytes of note.md returned %d bytes, want the file's %d", c.req.Size, len(got), len(note))
			}
		})
	}
}

// Syncthing is built with patch 011 until its base holds upstream commit
// 604b5e16 (v2.2.0 and later), which has both statements itself.
func TestForkPatch011_TheEngineCarriesThePatch(t *testing.T) {
	root := filepath.Join("..", "_syncthing_patched")
	for _, c := range []struct{ file, recv, method, statement string }{
		{"lib/protocol/bufferpool.go", "bufferPool", "Get", "clear(bs[:cap(bs)])"},
		{"lib/model/model.go", "model", "Request", "res.data = res.data[:n]"},
	} {
		file := filepath.Join(root, filepath.FromSlash(c.file))
		if !forkPatch011MethodHas(t, file, c.recv, c.method, c.statement) {
			t.Errorf("(*%s).%s in %s lacks %q: Syncthing was built without "+
				"go/patches/syncthing/011-clear-pooled-buffers-and-return-only-the-bytes-read.patch. "+
				"Carry the patch forward; it is dropped on purpose only once the pinned Syncthing "+
				"holds upstream commit 604b5e16 (v2.2.0 and later), which has this statement itself",
				c.recv, c.method, c.file, c.statement)
		}
	}
}

// forkPatch011MethodHas reports whether the method name of type recv in
// file holds statement, as gofmt prints it, at any depth.
func forkPatch011MethodHas(t *testing.T, file, recv, name, statement string) bool {
	t.Helper()
	fset := token.NewFileSet()
	parsed, err := parser.ParseFile(fset, file, nil, 0)
	if err != nil {
		t.Fatalf("parse the generated engine (run make patch first): %v", err)
	}
	for _, decl := range parsed.Decls {
		fn, ok := decl.(*ast.FuncDecl)
		if !ok || fn.Name.Name != name || fn.Recv == nil || len(fn.Recv.List) != 1 || fn.Body == nil {
			continue
		}
		star, ok := fn.Recv.List[0].Type.(*ast.StarExpr)
		if !ok {
			continue
		}
		if ident, ok := star.X.(*ast.Ident); !ok || ident.Name != recv {
			continue
		}
		found := false
		ast.Inspect(fn.Body, func(n ast.Node) bool {
			switch n.(type) {
			case *ast.AssignStmt, *ast.ExprStmt:
				var b strings.Builder
				if err := format.Node(&b, fset, n); err != nil {
					t.Fatal(err)
				}
				if b.String() == statement {
					found = true
				}
			}
			return !found
		})
		return found
	}
	t.Fatalf("%s has no method %s on *%s: Syncthing changed, read it again", file, name, recv)
	return false
}

// forkPatch011Requester is a second device that talks to the bridge's
// Syncthing at the protocol level, so that it can send any request.
type forkPatch011Requester struct {
	conn     protocol.Connection
	folderID string
	dir      string
}

func startForkPatch011Requester(t *testing.T) *forkPatch011Requester {
	t.Helper()
	configDir := testConfigDir(t)
	if errMsg := StartSyncthing(configDir); errMsg != "" {
		t.Fatalf("StartSyncthing() failed: %s", errMsg)
	}
	listen := "127.0.0.1:" + strconv.Itoa(freePort(t))
	mu.Lock()
	err := commitConfigLocked(func(cfg *config.Configuration) {
		cfg.Options.RawListenAddresses = []string{"tcp://" + listen}
		cfg.Options.GlobalAnnEnabled = false
		cfg.Options.LocalAnnEnabled = false
		cfg.Options.RelaysEnabled = false
		cfg.Options.NATEnabled = false
	})
	mu.Unlock()
	if err != nil {
		t.Fatalf("pin Syncthing to loopback: %v", err)
	}

	// Syncthing accepts a device whose certificate names "syncthing".
	cert, err := tlsutil.NewCertificateInMemory("syncthing", 1)
	if err != nil {
		t.Fatal(err)
	}
	id := protocol.NewDeviceID(cert.Certificate[0])
	if errMsg := AddDevice(id.String(), "Requester"); errMsg != "" {
		t.Fatalf("AddDevice() = %q", errMsg)
	}
	const folderID = "fork-patch-011"
	dir := filepath.Join(configDir, folderID)
	if errMsg := AddFolder(folderID, "Fork Patch 011", dir); errMsg != "" {
		t.Fatalf("AddFolder() = %q", errMsg)
	}
	waitForFolderMarkerFile(t, folderID)
	if errMsg := ShareFolderWithDevice(folderID, id.String()); errMsg != "" {
		t.Fatalf("ShareFolderWithDevice() = %q", errMsg)
	}

	var tc *tls.Conn
	waitFor(t, "Syncthing to accept a connection on "+listen, 30*time.Second, func() bool {
		c, err := tls.DialWithDialer(&net.Dialer{Timeout: 2 * time.Second}, "tcp", listen, &tls.Config{
			Certificates:       []tls.Certificate{cert},
			InsecureSkipVerify: true, // checked against the bridge's device ID below
			NextProtos:         []string{"bep/1.0"},
			MinVersion:         tls.VersionTLS13,
		})
		if err != nil {
			return false
		}
		tc = c
		return true
	})
	engineID := protocol.NewDeviceID(tc.ConnectionState().PeerCertificates[0].Raw)
	if engineID.String() != DeviceID() {
		tc.Close()
		t.Fatalf("connected to %s, want the bridge's %s", engineID, DeviceID())
	}
	_ = tc.SetDeadline(time.Now().Add(20 * time.Second))
	if _, err := protocol.ExchangeHello(tc, protocol.Hello{
		DeviceName:     "Requester",
		ClientName:     "syncthing",
		ClientVersion:  "v2.0.15",
		NumConnections: 1,
		Timestamp:      time.Now().UnixNano(),
	}); err != nil {
		tc.Close()
		t.Fatalf("exchange hello: %v", err)
	}
	_ = tc.SetDeadline(time.Time{})

	conn := protocol.NewConnection(engineID, tc, tc, tc, forkPatch011Model{}, forkPatch011ConnInfo{tc}, protocol.CompressionNever, protocol.NewKeyGenerator())
	conn.Start()
	t.Cleanup(func() { conn.Close(errors.New("test done")) })
	// Syncthing handles no request before the device's cluster config.
	conn.ClusterConfig(&protocol.ClusterConfig{}, nil)
	waitFor(t, "the bridge to report the requester connected", 30*time.Second, func() bool {
		return bridgeConnected(id.String())
	})
	return &forkPatch011Requester{conn: conn, folderID: folderID, dir: dir}
}

func (r *forkPatch011Requester) write(t *testing.T, name string, data []byte) {
	t.Helper()
	if err := os.WriteFile(filepath.Join(r.dir, name), data, 0o600); err != nil {
		t.Fatal(err)
	}
}

func (r *forkPatch011Requester) send(req protocol.Request) ([]byte, error) {
	req.Folder = r.folderID
	ctx, cancel := context.WithTimeout(context.Background(), 30*time.Second)
	defer cancel()
	return r.conn.Request(ctx, &req)
}

func (r *forkPatch011Requester) request(t *testing.T, req protocol.Request) []byte {
	t.Helper()
	data, err := r.send(req)
	if err != nil {
		t.Fatalf("a request for %d bytes of %s: %v", req.Size, req.Name, err)
	}
	return data
}

// waitServed waits until the folder runs with the device in its share list:
// before that, Syncthing answers every request with an error.
func (r *forkPatch011Requester) waitServed(t *testing.T, req protocol.Request, want []byte) {
	t.Helper()
	waitFor(t, "Syncthing to answer a request for "+req.Name, 30*time.Second, func() bool {
		data, err := r.send(req)
		return err == nil && bytes.Equal(data, want)
	})
}

// forkPatch011Model is the requesting device's side: it takes what Syncthing
// sends and serves nothing.
type forkPatch011Model struct{}

func (forkPatch011Model) Index(protocol.Connection, *protocol.Index) error { return nil }
func (forkPatch011Model) IndexUpdate(protocol.Connection, *protocol.IndexUpdate) error {
	return nil
}
func (forkPatch011Model) Request(protocol.Connection, *protocol.Request) (protocol.RequestResponse, error) {
	return nil, protocol.ErrNoSuchFile
}
func (forkPatch011Model) ClusterConfig(protocol.Connection, *protocol.ClusterConfig) error {
	return nil
}
func (forkPatch011Model) Closed(protocol.Connection, error) {}
func (forkPatch011Model) DownloadProgress(protocol.Connection, *protocol.DownloadProgress) error {
	return nil
}

type forkPatch011ConnInfo struct{ conn *tls.Conn }

func (forkPatch011ConnInfo) Type() string             { return "tcp-client" }
func (forkPatch011ConnInfo) Transport() string        { return "tcp" }
func (forkPatch011ConnInfo) IsLocal() bool            { return true }
func (c forkPatch011ConnInfo) RemoteAddr() net.Addr   { return c.conn.RemoteAddr() }
func (forkPatch011ConnInfo) Priority() int            { return 0 }
func (forkPatch011ConnInfo) String() string           { return "requester" }
func (forkPatch011ConnInfo) Crypto() string           { return "TLS1.3" }
func (forkPatch011ConnInfo) EstablishedAt() time.Time { return time.Time{} }
func (forkPatch011ConnInfo) ConnectionID() string     { return "requester" }
