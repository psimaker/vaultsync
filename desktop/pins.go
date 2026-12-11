package main

import (
	"strconv"
	"strings"
)

// The one stock Syncthing release this agent installs (decision 046). The
// checksums are part of this binary, never fetched next to the download: an
// archive that does not match is refused before anything is unpacked.
//
// Bumping the pin is a reviewed change: the new version, the four archive
// checksums from the release's signed sha256sum.txt.asc cross-checked against
// GitHub's asset digests, and a green Desktop Syncthing E2E on the new
// archive (the engine's generated config.xml shape is pinned with it).
const syncthingVersion = "v2.2.0"

// keepEngineFrom is the oldest Syncthing a run keeps running when this pin
// cannot be installed (#267, decision 078): one whose config and REST API
// this agent can drive — the Desktop Syncthing E2E with that version's
// archive under this agent passed. A bump that changes the engine's config
// shape or the API the agent uses raises it to the new pin, which keeps no
// older engine at all.
const keepEngineFrom = "v2.1.6"

// engineNewer: Syncthing version a (vX.Y.Z — a suffix such as -rc.1 aside)
// is newer than b. A version that does not read as one is not newer.
func engineNewer(a, b string) bool {
	va, ok := engineVersion(a)
	if !ok {
		return false
	}
	vb, ok := engineVersion(b)
	if !ok {
		return false
	}
	for i := range va {
		if va[i] != vb[i] {
			return va[i] > vb[i]
		}
	}
	return false
}

// recordedEngineNewer: the Syncthing agent.json records is newer than this
// build's pin — or reads as no version this build knows: either way this
// build may be the older one, and installs nothing over it (decision 054).
// Nothing recorded is a first setup.
func recordedEngineNewer(recorded string) bool {
	if recorded == "" {
		return false
	}
	if _, ok := engineVersion(recorded); !ok {
		return true
	}
	return engineNewer(recorded, syncthingVersion)
}

func engineVersion(v string) ([3]int, bool) {
	var out [3]int
	core, _, _ := strings.Cut(strings.TrimPrefix(v, "v"), "-")
	parts := strings.Split(core, ".")
	if len(parts) != 3 {
		return out, false
	}
	for i, p := range parts {
		n, err := strconv.Atoi(p)
		if err != nil || n < 0 {
			return out, false
		}
		out[i] = n
	}
	return out, true
}

// syncthingDownloadBase is where the pinned archives come from; a test
// points it at a local server (the checksum still decides).
var syncthingDownloadBase = "https://github.com/syncthing/syncthing/releases/download/" + syncthingVersion + "/"

type syncthingPin struct {
	archive string // release asset name
	sha256  string // of the archive, lower-case hex
	binary  string // the syncthing executable inside the archive
}

var syncthingPins = map[string]syncthingPin{
	"darwin/amd64": {
		archive: "syncthing-macos-amd64-v2.2.0.zip",
		sha256:  "dbeed9ad6030fa4c1fbc8dd4871dd212711846346193e3ba8ff639575f60962f",
		binary:  "syncthing-macos-amd64-v2.2.0/syncthing",
	},
	"darwin/arm64": {
		archive: "syncthing-macos-arm64-v2.2.0.zip",
		sha256:  "03b1a6e64ee32d953d3f4739e6e5134eb8ad6595045a55c1961427e47f3b73c4",
		binary:  "syncthing-macos-arm64-v2.2.0/syncthing",
	},
	"linux/amd64": {
		archive: "syncthing-linux-amd64-v2.2.0.tar.gz",
		sha256:  "7482a95771c7ac7adf1b59dd1c471ca11ab54387c35557a209d09a7b363dcda4",
		binary:  "syncthing-linux-amd64-v2.2.0/syncthing",
	},
	"linux/arm64": {
		archive: "syncthing-linux-arm64-v2.2.0.tar.gz",
		sha256:  "b318c3e4952685cc339587a5039a704e5f6c74fe39dd734b5623306f83ae4a36",
		binary:  "syncthing-linux-arm64-v2.2.0/syncthing",
	},
}
