package main

import (
	"net"
	"net/http"
	"net/http/httptest"
	"strconv"
	"testing"
)

// The Hub's Syncthing E2E hands each engine its GUI and sync port from picks
// that cannot return the same port (#427). A pick that listens on port 0 and
// closes at once leaves the port free for the next pick: on Linux two such
// picks back to back met 27 times in 200,000 tries, and the engine then
// cannot bind one of its two ports. A held port stays bound until it is
// released. While it is held, nobody binds it, and no other pick returns it:
// not another hold and not an httptest server like the pairing server the
// E2E starts. After the release it is free for the engine.
func TestIssue427_TwoPortsPickedBackToBackAreNeverTheSame(t *testing.T) {
	for range 4096 {
		gui, releaseGUI := holdPort(t)
		listen, releaseListen := holdPort(t)
		if gui == listen {
			t.Fatalf("holdPort returned %d for the GUI and the sync port", gui)
		}
		releaseGUI()
		releaseListen()
	}
}

func TestIssue427_AHeldPortIsNotPickedAgainUntilItIsReleased(t *testing.T) {
	held := map[int]bool{}
	for range 64 {
		port, _ := holdPort(t)
		if held[port] {
			t.Fatalf("holdPort returned %d twice", port)
		}
		held[port] = true
	}
	for port := range held {
		if l, err := net.Listen("tcp", "127.0.0.1:"+strconv.Itoa(port)); err == nil {
			l.Close()
			t.Fatalf("port %d could be bound while it was held", port)
		}
	}
	for range 64 {
		srv := httptest.NewServer(http.NotFoundHandler())
		port := srv.Listener.Addr().(*net.TCPAddr).Port
		srv.Close()
		if held[port] {
			t.Fatalf("an httptest server listened on %d, a held port", port)
		}
	}

	port, release := holdPort(t)
	release()
	l, err := net.Listen("tcp", "127.0.0.1:"+strconv.Itoa(port))
	if err != nil {
		t.Fatalf("port %d cannot be bound after its release: %v", port, err)
	}
	l.Close()
}
