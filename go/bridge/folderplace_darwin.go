//go:build darwin

package bridge

import (
	"unsafe"

	"golang.org/x/sys/unix"
)

// handleResolution is true where an open directory can name itself.
const handleResolution = true

// resolveByHandle names an existing directory as the kernel does, through an
// open handle of it (fcntl F_GETPATH). Unlike the walk it reads that
// directory only, not each one above it, which a sandbox may refuse (decision
// 102). A variable, so that a test can refuse it.
var resolveByHandle = func(dir string) (string, error) {
	var fd int
	var err error
	for {
		// The runtime's own signals can interrupt an open on a slow volume;
		// the os package asks again, and so does this.
		fd, err = unix.Open(dir, unix.O_RDONLY|unix.O_DIRECTORY|unix.O_CLOEXEC, 0)
		if err != unix.EINTR {
			break
		}
	}
	if err != nil {
		return "", err
	}
	defer unix.Close(fd)
	// F_GETPATH writes up to MAXPATHLEN bytes through the pointer it is
	// given. x/sys exports no call for it; FcntlFstore passes its pointer
	// through to fcntl unchanged, and the buffer is far larger than the
	// Fstore_t the signature names.
	var buf [unix.PathMax]byte
	if err := unix.FcntlFstore(uintptr(fd), unix.F_GETPATH, (*unix.Fstore_t)(unsafe.Pointer(&buf[0]))); err != nil {
		return "", err
	}
	return unix.ByteSliceToString(buf[:]), nil
}
