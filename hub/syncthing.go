package main

import (
	"context"
	"errors"
	"fmt"
	"net"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"time"

	"github.com/psimaker/vaultsync/hub/syncthing"
)

// The Hub talks to exactly one Syncthing instance — its own — over the REST
// API on loopback. The client lives in the syncthing package, which the
// device side (the `pair` command, the vaultsync desktop agent) shares; this
// file keeps how the Hub finds its own instance.

type (
	SyncthingClient  = syncthing.Client
	deviceConfig     = syncthing.DeviceConfig
	folderDevice     = syncthing.FolderDevice
	versioningConfig = syncthing.VersioningConfig
	folderConfig     = syncthing.FolderConfig
	apiError         = syncthing.APIError
)

// NewSyncthingClient builds a client (syncthing.NewClient): redirects are
// refused so the API key never follows one to another host.
func NewSyncthingClient(apiURL, apiKey string) *SyncthingClient {
	return syncthing.NewClient(apiURL, apiKey)
}

// newSyncthingClientTLS trusts exactly Syncthing's own GUI certificate when
// certPath is set (syncthing.NewClientTLS).
func newSyncthingClientTLS(apiURL, apiKey, certPath string) (*SyncthingClient, error) {
	return syncthing.NewClientTLS(apiURL, apiKey, certPath)
}

// --- config.xml discovery ---------------------------------------------------

// errNoSyncthingConfig marks "no readable config.xml yet" so a first-boot
// waiter can keep polling instead of failing on a race with Syncthing's own
// startup.
var errNoSyncthingConfig = errors.New("no Syncthing config.xml found")

// detectedSyncthing carries the values resolved from a config.xml.
type detectedSyncthing struct {
	APIKey string
	APIURL string
	Source string
	// CertPath is Syncthing's own GUI certificate when the detected GUI uses
	// TLS and no URL override is in effect; empty otherwise.
	CertPath string
}

// syncthingConfigCandidates lists where to look for config.xml, most specific
// first. Mirrors notify's probe order for the paths that matter to a Hub or a
// desktop with a stock Syncthing.
func syncthingConfigCandidates() []string {
	var paths []string
	if c := strings.TrimSpace(os.Getenv("SYNCTHING_CONFIG")); c != "" {
		paths = append(paths, c)
	}
	home, _ := os.UserHomeDir()
	switch runtime.GOOS {
	case "darwin":
		if home != "" {
			paths = append(paths, filepath.Join(home, "Library", "Application Support", "Syncthing", "config.xml"))
		}
	case "windows":
		if la := strings.TrimSpace(os.Getenv("LOCALAPPDATA")); la != "" {
			paths = append(paths, filepath.Join(la, "Syncthing", "config.xml"))
		}
	default:
		if xdg := strings.TrimSpace(os.Getenv("XDG_STATE_HOME")); xdg != "" {
			paths = append(paths, filepath.Join(xdg, "syncthing", "config.xml"))
		}
		if home != "" {
			paths = append(paths, filepath.Join(home, ".local", "state", "syncthing", "config.xml"))
		}
		if xdg := strings.TrimSpace(os.Getenv("XDG_CONFIG_HOME")); xdg != "" {
			paths = append(paths, filepath.Join(xdg, "syncthing", "config.xml"))
		}
		if home != "" {
			paths = append(paths, filepath.Join(home, ".config", "syncthing", "config.xml"))
		}
	}
	paths = append(paths,
		"/var/syncthing/config/config.xml", // official syncthing/syncthing image (STHOMEDIR)
		"/config/config.xml",               // linuxserver/syncthing image
		"/var/syncthing/config.xml",
		"/var/lib/syncthing/config.xml",
	)
	return paths
}

// detectSyncthing resolves API key and URL from the first readable config.xml.
// apiURLOverride wins over the address in the file (a containerised Hub reaches
// Syncthing on a published port, not the container-internal bind address).
func detectSyncthing(apiURLOverride string) (detectedSyncthing, error) {
	var lastErr error
	for _, p := range syncthingConfigCandidates() {
		f, err := os.Open(p)
		if err != nil {
			if !os.IsNotExist(err) {
				lastErr = fmt.Errorf("%s: %w", p, err)
			}
			continue
		}
		gui, err := syncthing.ParseGUIConfig(f)
		f.Close()
		if err != nil {
			return detectedSyncthing{}, fmt.Errorf("%s: parse config.xml: %w", p, err)
		}
		if strings.TrimSpace(gui.APIKey) == "" {
			// Syncthing writes config.xml before the GUI section is complete on
			// first boot; treat as not-yet-there so the caller retries.
			lastErr = fmt.Errorf("%s: %w (no apikey yet)", p, errNoSyncthingConfig)
			continue
		}
		d := detectedSyncthing{APIKey: strings.TrimSpace(gui.APIKey), Source: p}
		if apiURLOverride != "" {
			d.APIURL = apiURLOverride
		} else {
			d.APIURL = guiURL(gui.Address, gui.TLS)
			if strings.EqualFold(gui.TLS, "true") {
				d.CertPath = filepath.Join(filepath.Dir(p), "https-cert.pem")
			}
		}
		return d, nil
	}
	if lastErr != nil {
		return detectedSyncthing{}, lastErr
	}
	return detectedSyncthing{}, errNoSyncthingConfig
}

func guiURL(address, tls string) string {
	address = strings.TrimSpace(address)
	if address == "" {
		address = "127.0.0.1:8384"
	}
	host, port, err := net.SplitHostPort(address)
	if err != nil {
		host, port = address, "8384"
	}
	if host == "" || host == "0.0.0.0" || host == "::" {
		host = "127.0.0.1"
	}
	scheme := "http"
	if strings.EqualFold(tls, "true") {
		scheme = "https"
	}
	return scheme + "://" + net.JoinHostPort(host, port)
}

// The waits for Syncthing. Variables so that tests need not take minutes.
var (
	// syncthingPoll is how often waitForSyncthing asks again.
	syncthingPoll = 2 * time.Second
	// syncthingConversionNote is how often a wait through Syncthing's
	// database conversion says it is still waiting.
	syncthingConversionNote = 5 * time.Minute
	// syncthingConversionLimit ends a wait through a conversion that has not
	// ended: five times the slowest one measured (50,204 files in 11 min 51 s
	// on a fiftieth of a CPU, #363), as the setup link's own wait (decision
	// 090). Started again by Docker, the service waits once more (decision 100).
	syncthingConversionLimit = time.Hour
)

// errSyncthingConverting is what a command that asks Syncthing once — status,
// vault, pair — says while Syncthing converts its database: at once, instead
// of a wait that could not end in time.
var errSyncthingConverting = errors.New("syncthing is converting its database to the 2.x format, which can take minutes on a large vault; try again once it is done (its own log ends the conversion with \"Migration complete\")")

// waitForSyncthing polls until config.xml is readable and the API answers, or
// the deadline passes. On a fresh Hub the Syncthing container writes its config
// a few seconds after start; the Hub must ride that out instead of crashing.
//
// While Syncthing 2.x converts a 1.x database it answers every request with
// syncthing.ErrDatabaseMigration (decision 100). throughConversion says what
// a wait does then. Set (serve, init), it waits: the timeout counts only from
// the last conversion answer, it says once that Syncthing converts, notes the
// minutes every syncthingConversionNote and says when Syncthing answers again;
// after syncthingConversionLimit of conversion it stops, and so does ctx.
// Unset (status, vault, pair), it returns errSyncthingConverting at the first
// conversion answer.
func waitForSyncthing(ctx context.Context, apiURLOverride string, timeout time.Duration, throughConversion bool, log func(string)) (*SyncthingClient, detectedSyncthing, error) {
	say := func(msg string) {
		if log != nil {
			log(msg)
		}
	}
	deadline := time.Now().Add(timeout)
	var lastErr error
	announced := false
	var converting, noted time.Time // zero until a conversion answer is seen
	for {
		det, err := detectSyncthing(apiURLOverride)
		if err == nil {
			var client *SyncthingClient
			client, err = newSyncthingClientTLS(det.APIURL, det.APIKey, det.CertPath)
			if err == nil {
				if perr := client.Ping(ctx); perr == nil {
					if !converting.IsZero() {
						say("Syncthing has finished converting its database.")
					}
					return client, det, nil
				} else {
					err = perr
				}
			}
		}
		lastErr = err
		converts := errors.Is(err, syncthing.ErrDatabaseMigration)
		if converts && !throughConversion {
			return nil, detectedSyncthing{}, errSyncthingConverting
		}
		if !announced {
			say("waiting for Syncthing to come up…")
			announced = true
		}
		now := time.Now()
		if converts {
			switch {
			case converting.IsZero():
				converting, noted = now, now
				say("Syncthing is converting its database to the 2.x format. This can take minutes on a large vault; the Hub waits for it and starts once Syncthing answers again.")
			case now.Sub(converting) >= syncthingConversionLimit:
				return nil, detectedSyncthing{}, fmt.Errorf("syncthing was still converting its database after %s; the Hub stops waiting, and started again it waits once more (Syncthing's own log shows whether the conversion goes on)", syncthingConversionLimit)
			case now.Sub(noted) >= syncthingConversionNote:
				noted = now
				say(fmt.Sprintf("The Hub has waited %d min for Syncthing to convert its database.", int(now.Sub(converting)/time.Minute)))
			}
			deadline = now.Add(timeout)
		}
		if now.After(deadline) {
			return nil, detectedSyncthing{}, fmt.Errorf("syncthing not reachable after %s: %w", timeout, lastErr)
		}
		select {
		case <-ctx.Done():
			return nil, detectedSyncthing{}, ctx.Err()
		case <-time.After(syncthingPoll):
		}
	}
}
