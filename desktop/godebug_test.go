package main

import (
	"runtime/debug"
	"slices"
	"strings"
	"testing"
)

// Without the godebug line in go.mod, a set SSL_CERT_FILE or SSL_CERT_DIR
// replaces the system certificate store on macOS and Windows.
func TestDecision113_SystemCertificateStoreIsKept(t *testing.T) {
	info, ok := debug.ReadBuildInfo()
	if !ok {
		t.Fatal("the test binary carries no build info")
	}
	const want = "x509sslcertoverrideplatform=0"
	for _, s := range info.Settings {
		if s.Key == "DefaultGODEBUG" && slices.Contains(strings.Split(s.Value, ","), want) {
			return
		}
	}
	t.Fatalf("go.mod must set godebug %s: see docs/decisions/113-system-certificate-store-with-ssl-cert-file.md", want)
}
