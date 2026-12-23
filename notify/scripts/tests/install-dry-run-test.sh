#!/usr/bin/env sh
# Hermetic smoke test for install.sh --dry-run (#82).
#
# Runs the installer against a fixture config.xml with every external command
# (docker, curl, sudo, systemctl) replaced by PATH shims, and asserts:
#   1. --dry-run exits 0 and changes nothing on disk.
#   2. The config owner's uid:gid lands in the printed docker/systemd commands
#      (a mismatched uid is the #1 setup failure the installer exists to avoid).
#   3. Nothing privileged is ever executed under --dry-run: the sudo/systemctl
#      shims are tripwires, docker/curl only answer the read-only probes.
#   4. Asset-name contract: the runtime-built release asset name matches the
#      name pattern docker.yml's release loop produces — a rename on either
#      side breaks installs at runtime, so both sides are asserted here.
#   5. On a Mac (uname pinned to Darwin) a helper release that needs a newer
#      macOS is refused before the download, in a dry run and for real, and
#      only when both versions are readable.
set -eu

SCRIPT_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
REPO_ROOT=$(CDPATH='' cd -- "$SCRIPT_DIR/../../.." && pwd)
INSTALL_SH="$REPO_ROOT/notify/scripts/install.sh"

SANDBOX=$(mktemp -d)
trap 'rm -rf "$SANDBOX"' EXIT

fail() {
	printf 'FAIL: %s\n' "$*" >&2
	exit 1
}

pass() {
	printf 'ok: %s\n' "$*"
}

# --- Sandbox layout ----------------------------------------------------------

mkdir -p "$SANDBOX/bin" "$SANDBOX/work" "$SANDBOX/home" "$SANDBOX/config" "$SANDBOX/results"
printf '<configuration></configuration>\n' >"$SANDBOX/config/config.xml"
CONFIG="$SANDBOX/config/config.xml"
EXPECTED_OWNER="$(id -u):$(id -g)"

VIOLATIONS="$SANDBOX/results/violations.log"

# Read-only probes are answered; anything else under --dry-run is a defect.
cat >"$SANDBOX/bin/docker" <<EOF
#!/bin/sh
case "\$1" in
	info) exit 0 ;;
	ps) exit 0 ;;
	*) echo "docker \$*" >>"$VIOLATIONS"; exit 1 ;;
esac
EOF

# Only the GitHub release-tag lookup is legitimate under --dry-run. FAKE_TAG
# is the newest helper release it finds.
LOOKUPS="$SANDBOX/results/lookups.log"
cat >"$SANDBOX/bin/curl" <<EOF
#!/bin/sh
for arg in "\$@"; do
	case "\$arg" in
		https://api.github.com/*)
			echo "\$arg" >>"$LOOKUPS"
			printf '"tag_name": "%s"\n' "\${FAKE_TAG:-notify-v0.0.0-test}"
			exit 0
			;;
	esac
done
echo "curl \$*" >>"$VIOLATIONS"
exit 1
EOF

# Tripwire with two read-only exceptions: the #87 cross-flavor guard probes
# is-enabled/is-active (answered "no such unit"); anything else under
# --dry-run must only be printed, never executed.
cat >"$SANDBOX/bin/systemctl" <<EOF
#!/bin/sh
case "\$1" in
	is-enabled | is-active) exit 4 ;;
	*) echo "systemctl \$*" >>"$VIOLATIONS"; exit 1 ;;
esac
EOF

# Pure tripwire: --dry-run must never escalate.
cat >"$SANDBOX/bin/sudo" <<EOF
#!/bin/sh
echo "sudo \$*" >>"$VIOLATIONS"
exit 1
EOF
chmod 755 "$SANDBOX/bin/docker" "$SANDBOX/bin/curl" "$SANDBOX/bin/sudo" "$SANDBOX/bin/systemctl"

snapshot() {
	(cd "$SANDBOX" && find work config home -type f | sort)
}

run_installer() {
	# env -i: the installer must not depend on ambient state; HOME and the
	# fixture config are the only inputs. Shims shadow the real tools.
	(
		cd "$SANDBOX/work" && env -i \
			PATH="$SANDBOX/bin:/usr/bin:/bin" \
			HOME="$SANDBOX/home" \
			SYNCTHING_CONFIG="$CONFIG" \
			VAULTSYNC_NOTIFY_MODE="$1" \
			sh "$INSTALL_SH" --dry-run
	)
}

BEFORE=$(snapshot)

# --- Run A: docker flavor ------------------------------------------------------

OUT_DOCKER="$SANDBOX/results/out-docker.txt"
run_installer docker >"$OUT_DOCKER" 2>&1 || {
	cat "$OUT_DOCKER" >&2
	fail "docker-mode --dry-run exited non-zero"
}
grep -q 'Dry run complete' "$OUT_DOCKER" || fail "docker mode: missing 'Dry run complete'"
grep -q 'would run: docker run -d --name vaultsync-notify' "$OUT_DOCKER" \
	|| fail "docker mode: start command not printed"
grep "would run: docker run -d" "$OUT_DOCKER" | grep -q -- "-u $EXPECTED_OWNER " \
	|| fail "docker mode: config owner $EXPECTED_OWNER missing from the printed docker run command"
# Re-run = deliberate re-resolution (#87): without an explicit pull, Docker
# silently keeps the old local version-tag target.
grep -q 'would run: docker pull ' "$OUT_DOCKER" \
	|| fail "docker mode: no docker pull before start — a re-run would keep the old image (#87)"
grep -q 'would run: docker pull ghcr.io/psimaker/vaultsync-notify:2.0.3' "$OUT_DOCKER" \
	|| fail "docker mode: default image is not the reviewed 2.0.3 tag"
grep -q 'runtime_image=[$]new_image_id' "$INSTALL_SH" \
	|| fail "docker mode: the successful pull is not converted to an immutable local image ID"
if grep -q 'continuing with the LOCAL image' "$INSTALL_SH"; then
	fail "docker mode: failed pulls still permit a stale local-image fallback"
fi
pass "docker mode: dry run clean, owner $EXPECTED_OWNER in the start command, pull before start"

# --- Run B: binary flavor ------------------------------------------------------

# Expected asset name, mapped exactly like install.sh's detect_asset.
case "$(uname -s)" in
	Linux) GOOS=linux ;;
	Darwin) GOOS=darwin ;;
	*) fail "unsupported test host: $(uname -s)" ;;
esac
case "$(uname -m)" in
	x86_64 | amd64) GOARCH=amd64 ;;
	aarch64 | arm64) GOARCH=arm64 ;;
	*) fail "unsupported test arch: $(uname -m)" ;;
esac
EXPECTED_ASSET="vaultsync-notify_${GOOS}_${GOARCH}"

OUT_BINARY="$SANDBOX/results/out-binary.txt"
run_installer binary >"$OUT_BINARY" 2>&1 || {
	cat "$OUT_BINARY" >&2
	fail "binary-mode --dry-run exited non-zero"
}
grep -q "would download: .*/notify-v0.0.0-test/$EXPECTED_ASSET " "$OUT_BINARY" \
	|| fail "binary mode: expected asset $EXPECTED_ASSET not in the download line"
pass "binary mode: runtime asset name is $EXPECTED_ASSET"

# The systemd unit is only rendered where a systemd host is detectable.
if [ "$GOOS" = linux ] && [ -d /run/systemd/system ]; then
	grep -q "User=$(id -u)\$" "$OUT_BINARY" || fail "systemd unit: User= line missing config owner uid"
	grep -q "Group=$(id -g)\$" "$OUT_BINARY" || fail "systemd unit: Group= line missing config owner gid"
	# Re-run = upgrade (#87): enable --now does NOT restart an already-active
	# unit, so the old process would keep running after a binary swap.
	grep -q 'systemctl restart vaultsync-notify' "$OUT_BINARY" \
		|| fail "systemd: no restart after enable — a re-run would keep the old process (#87)"
	pass "systemd unit: runs as config owner $EXPECTED_OWNER, restart on re-run"
else
	pass "systemd unit render skipped (no systemd on this host)"
fi

# --- Run C: a Mac too old for the helper release --------------------------------

# uname is pinned to a Mac, launchctl is a tripwire, and the sw_vers stand-in
# lies in a folder of its own: without it the installer meets the real one on
# a Mac and none on Linux. In compatibility mode it answers 10.16, as macOS does.
mkdir -p "$SANDBOX/mac-bin" "$SANDBOX/sw_vers-bin"
cat >"$SANDBOX/mac-bin/uname" <<'EOF'
#!/bin/sh
case "$1" in
	-m) echo arm64 ;;
	*) echo "${FAKE_OS:-Darwin}" ;;
esac
EOF
cat >"$SANDBOX/mac-bin/launchctl" <<EOF
#!/bin/sh
echo "launchctl \$*" >>"$VIOLATIONS"
exit 1
EOF
cat >"$SANDBOX/sw_vers-bin/sw_vers" <<'EOF'
#!/bin/sh
[ "$*" = "-productVersion" ] || exit 2
if [ "${SYSTEM_VERSION_COMPAT:-}" = 1 ]; then
	echo 10.16
	exit 0
fi
printf '%s\n' "$FAKE_MACOS"
[ -z "${FAKE_MACOS_FAILS:-}" ] || exit 1
EOF
chmod 755 "$SANDBOX/mac-bin/uname" "$SANDBOX/mac-bin/launchctl" "$SANDBOX/sw_vers-bin/sw_vers"

MAC_PATH="$SANDBOX/sw_vers-bin:$SANDBOX/mac-bin:$SANDBOX/bin:/usr/bin:/bin"
mac_install() { # PATH MACOS RELEASE [ENV=VALUE…] COMMAND…: COMMAND on that Mac, with that release the newest
	mac_path=$1
	mac_version=$2
	mac_release=$3
	shift 3
	(
		cd "$SANDBOX/work" && env -i PATH="$mac_path" HOME="$SANDBOX/home" SYNCTHING_CONFIG="$CONFIG" \
			FAKE_MACOS="$mac_version" FAKE_TAG="notify-v$mac_release" "$@"
	)
}
goes_on() { # PATH MACOS RELEASE [ENV=VALUE…]: a dry run plans the download of RELEASE
	out=$(mac_install "$@" sh "$INSTALL_SH" --dry-run 2>&1) || fail "the installer stopped at $3 on macOS '$2':
$out"
	printf '%s\n' "$out" | grep -q "would download: .*/notify-v$3/vaultsync-notify_" || fail "the installer does not plan $3 on macOS '$2':
$out"
}
stopped() { # NEEDED MACOS RELEASE: the last output is the refusal, after the release lookup and nothing else
	[ "$(printf '%s\n' "$out" | tail -1)" = "ERROR: vaultsync-notify $3 needs macOS $1 or newer; this Mac has macOS $2. Nothing was changed." ] ||
		fail "the refusal of $3 on macOS $2 does not say why:
$out"
	[ -s "$LOOKUPS" ] || fail "$3 was refused without a release lookup"
	[ ! -e "$VIOLATIONS" ] || fail "more than the release lookup ran before the refusal of $3 on macOS $2: $(cat "$VIOLATIONS")"
	rm -f "$LOOKUPS"
}
refused() { # NEEDED MACOS RELEASE [ENV=VALUE…]: a dry run and a real run both stop
	needed=$1
	shift
	rm -f "$LOOKUPS"
	if out=$(mac_install "$MAC_PATH" "$@" sh "$INSTALL_SH" --dry-run 2>&1); then
		fail "a dry run plans $2 on macOS $1:
$out"
	fi
	stopped "$needed" "$1" "$2"
	if out=$(mac_install "$MAC_PATH" "$@" sh "$INSTALL_SH" 2>&1); then
		fail "the installer installs $2 on macOS $1:
$out"
	fi
	stopped "$needed" "$1" "$2"
}

# An older helper is in place: a refused run neither runs nor replaces it.
mkdir -p "$SANDBOX/home/.local/bin"
printf '#!/bin/sh\necho "old helper $*" >>"%s"\n' "$VIOLATIONS" >"$SANDBOX/home/.local/bin/vaultsync-notify"
chmod 755 "$SANDBOX/home/.local/bin/vaultsync-notify"
cp "$SANDBOX/home/.local/bin/vaultsync-notify" "$SANDBOX/results/old-helper"
for v in 12 12.0 12.7.6 11.7.10 10.15.7; do
	for r in 2.0.4 2.0.10 2.1.0 3.0.0 10.0.0; do
		refused 13 "$v" "$r"
	done
done
for v in 11 11.7.10 10.15.7; do
	refused 12 "$v" 2.0.3
	refused 12 "$v" 2.0.2
done
# An exported SYSTEM_VERSION_COMPAT=1 does not hide the version.
refused 13 12.7.6 2.1.0 SYSTEM_VERSION_COMPAT=1
cmp -s "$SANDBOX/home/.local/bin/vaultsync-notify" "$SANDBOX/results/old-helper" || fail "a refused run changed the installed helper"
rm -r "$SANDBOX/home/.local"
[ "$BEFORE" = "$(snapshot)" ] || fail "a refused run created or removed files: $(snapshot)"
pass "on macOS 12 and older a helper release after 2.0.3 is refused before the download, on macOS 11 and older any release"

for v in 12 12.0 12.7.6; do
	for r in 2.0.3 2.0.2 1.99.99; do
		goes_on "$MAC_PATH" "$v" "$r"
	done
	# A tag that is not three plain numbers is no proof.
	for r in 2.1 2.1.0.1 v2.1.0 02.1.0 2.01.0 2.1.x 2.1.0-rc.1 2.0.1000000000; do
		goes_on "$MAC_PATH" "$v" "$r"
	done
done
for v in 13 13.0 26.5 27.2 120.1 012.7 10.16 10.16.1 "" "unknown" "macOS 12"; do
	goes_on "$MAC_PATH" "$v" 2.1.0
done
goes_on "$MAC_PATH" 12.7.6 2.1.0 FAKE_MACOS_FAILS=1
goes_on "$SANDBOX/mac-bin:$SANDBOX/bin:/usr/bin:/bin" "none" 2.1.0
goes_on "$MAC_PATH" 11.7.10 2.1.0 FAKE_OS=Linux VAULTSYNC_NOTIFY_MODE=binary
pass "2.0.3 installs on macOS 12, a newer release on macOS 13 and wherever the version is no proof"

# The comparison itself, for pairs the release the installer names cannot show.
eval "$(sed -n -e '/^is_release() {/,/^}/p' -e '/^version_newer() {/,/^}/p' "$INSTALL_SH")"
for pair in 2.0.4:2.0.3 2.0.10:2.0.9 2.1.0:2.0.9 2.10.0:2.9.9 3.0.0:2.9.9 10.0.0:9.9.9; do
	version_newer "${pair%%:*}" "${pair#*:}" || fail "${pair%%:*} does not count as newer than ${pair#*:}"
	if version_newer "${pair#*:}" "${pair%%:*}"; then
		fail "${pair#*:} counts as newer than ${pair%%:*}"
	fi
done
if version_newer 2.0.3 2.0.3; then
	fail "a release counts as newer than itself"
fi
for v in 0.0.0 2.0.3 10.20.999999999; do
	is_release "$v" || fail "$v does not count as a release"
done
pass "releases compare as three integers"

# --- Cross-run assertions ------------------------------------------------------

[ ! -e "$VIOLATIONS" ] || {
	cat "$VIOLATIONS" >&2
	fail "--dry-run executed a command it must only print (see above)"
}
pass "no privileged or mutating command was executed"

AFTER=$(snapshot)
[ "$BEFORE" = "$AFTER" ] || {
	printf 'before:\n%s\nafter:\n%s\n' "$BEFORE" "$AFTER" >&2
	fail "--dry-run created or removed files"
}
pass "no files created or removed"

# --- Asset-name contract: install.sh <-> docker.yml release loop ---------------

grep -qF 'vaultsync-notify_%s_%s' "$INSTALL_SH" \
	|| fail "install.sh no longer builds asset names as vaultsync-notify_<goos>_<goarch>"
# The ${output_directory}/${goos}/${goarch} literals belong to docker.yml, not
# this shell. Both dist and verify-dist use the same exact name before cmp.
# shellcheck disable=SC2016
grep -qF 'out="${output_directory}/vaultsync-notify_${goos}_${goarch}"' "$REPO_ROOT/.github/workflows/docker.yml" \
	|| fail "docker.yml release loop no longer produces vaultsync-notify_<goos>_<goarch> assets"
pass "asset-name contract holds on both sides"

grep -q 'Could not fetch SHA256SUMS.*no binary was installed' "$INSTALL_SH" \
	|| fail "binary mode: missing checksum assets do not fail closed"
grep -q 'sha256sum or shasum is required.*no binary was installed' "$INSTALL_SH" \
	|| fail "binary mode: a missing SHA-256 implementation does not fail closed"
grep -q 'matches != 1' "$INSTALL_SH" \
	|| fail "binary mode: a missing or duplicate asset checksum does not fail closed"
grep -q 'non-canonical checksum' "$INSTALL_SH" \
	|| fail "binary mode: malformed checksum text does not fail closed"
pass "binary install requires one canonical checksum and cannot bypass verification"

printf 'All install.sh --dry-run smoke tests passed.\n'
