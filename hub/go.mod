module github.com/psimaker/vaultsync/hub

go 1.27.5

// Keep the system certificate store when SSL_CERT_FILE is set (decision 113).
godebug x509sslcertoverrideplatform=0

require (
	filippo.io/edwards25519 v1.2.0
	github.com/skip2/go-qrcode v0.0.0-20200617195104-da1b6568686e
)
