module github.com/psimaker/vaultsync/desktop

go 1.27.5

// Keep the system certificate store when SSL_CERT_FILE is set (decision 113).
godebug x509sslcertoverrideplatform=0

// The pairing client, the Syncthing REST client and the device-side accept
// guard come from the Hub's module (decision 045's pattern, like go/).
replace github.com/psimaker/vaultsync/hub => ../hub

require (
	fyne.io/systray v1.12.2
	github.com/godbus/dbus/v5 v5.2.4
	github.com/psimaker/vaultsync/hub v0.0.0-00010101000000-000000000000
	golang.org/x/sys v0.51.0
)

require filippo.io/edwards25519 v1.2.0 // indirect
