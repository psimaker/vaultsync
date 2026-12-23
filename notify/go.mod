module github.com/psimaker/vaultsync/notify

go 1.27.5

// Keep the system certificate store when SSL_CERT_FILE is set (decision 113).
godebug x509sslcertoverrideplatform=0

require github.com/gobwas/glob v0.2.3

// Match the exact glob implementation used by the bundled Syncthing version.
replace github.com/gobwas/glob v0.2.3 => github.com/calmh/glob v0.0.0-20220615080505-1d823af5017b
