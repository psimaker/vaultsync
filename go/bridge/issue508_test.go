package bridge

import (
	"errors"
	"net"
	"testing"
)

// #508: the test peer took its API port and its sync port from two calls of
// freePort, each of which listened on port 0 and closed the listener again.
// The kernel may give the port just closed to the next such listen (on Linux
// about once in 5,000 pairs), so both could be one port: the peer could not
// bind its API ("address already in use") and the test waited for it until
// it timed out. freePort now never returns a port twice.

// fakeListener stands for a listener the kernel put on port; nothing is bound.
type fakeListener struct {
	port   int
	closed *int
}

func (f fakeListener) Accept() (net.Conn, error) { return nil, errors.New("fake listener") }
func (f fakeListener) Close() error              { *f.closed++; return nil }
func (f fakeListener) Addr() net.Addr {
	return &net.TCPAddr{IP: net.IPv4(127, 0, 0, 1), Port: f.port}
}

// fakeKernel answers each listen on port 0 with the next of ports.
func fakeKernel(ports []int, listens, closed *int) func() (net.Listener, error) {
	return func() (net.Listener, error) {
		if *listens >= len(ports) {
			return nil, errors.New("the fake kernel has no more ports")
		}
		port := ports[*listens]
		*listens++
		return fakeListener{port: port, closed: closed}, nil
	}
}

func TestIssue508_APortIsNeverHandedOutTwice(t *testing.T) {
	// The kernel gives the port it just freed to the next listen, as it did
	// for the peer's API and sync port, and again later.
	listens, closed := 0, 0
	src := &portSource{listen: fakeKernel([]int{40001, 40001, 40002, 40001, 40002, 40003}, &listens, &closed)}
	var got []int
	for i := 0; i < 3; i++ {
		port, err := src.take()
		if err != nil {
			t.Fatalf("take %d: %v", i+1, err)
		}
		got = append(got, port)
	}
	want := []int{40001, 40002, 40003}
	for i := range want {
		if got[i] != want[i] {
			t.Fatalf("ports handed out = %v, want %v: a port went out twice", got, want)
		}
	}
	if closed != listens {
		t.Fatalf("%d of %d listeners closed: take must leave none open", closed, listens)
	}
}

func TestIssue508_TakeGivesUpWhenTheKernelOnlyRepeats(t *testing.T) {
	repeats := make([]int, 100)
	for i := range repeats {
		repeats[i] = 40001
	}
	listens, closed := 0, 0
	src := &portSource{listen: fakeKernel(repeats, &listens, &closed)}
	if port, err := src.take(); err != nil || port != 40001 {
		t.Fatalf("first take = %d, %v; want 40001", port, err)
	}
	if port, err := src.take(); err == nil {
		t.Fatalf("second take = %d; want an error, the kernel only repeats a port handed out", port)
	}
	if closed != listens {
		t.Fatalf("%d of %d listeners closed: take must leave none open", closed, listens)
	}
}

func TestIssue508_FreePortGivesEveryCallAPortOfItsOwn(t *testing.T) {
	seen := map[int]bool{}
	for i := 0; i < 200; i++ {
		port := freePort(t)
		if seen[port] {
			t.Fatalf("freePort returned %d twice", port)
		}
		seen[port] = true
	}
}
