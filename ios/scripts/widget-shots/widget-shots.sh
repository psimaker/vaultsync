#!/bin/sh
# Pictures of VaultSync's Home Screen widget in every state, on a simulator
# (#510).
#
#   ios/scripts/widget-shots/widget-shots.sh [options] <output folder>
#
# Three steps, all by default:
#   build   VaultSync for the simulator (Debug, signed to run locally, so the
#           widget shares the app's group container) and the driver next to
#           this script (driver/, an XCUITest bundle).
#   place   puts the small and the medium widget on the simulator's Home
#           Screen and records their frames.
#   shots   for each language, appearance, text size and state: launches
#           VaultSync with the widget-preview fixture, which writes the
#           state's snapshot and asks the widget for a new timeline, returns
#           to the Home Screen and saves each widget as
#           <output folder>/<language>/<text size>/<appearance>/<state>-<small|medium>.png
#
# Options (each list is one quoted argument):
#   --only <step>           run one step: build, place or shots
#   --udid <udid>           use this simulator; it is never deleted, and its
#                           widgets are placed once (the frames are kept in
#                           the --derived-data folder). Without it a new one
#                           is made, and deleted at the end unless --keep.
#   --device <name>         device type of a new simulator (default "iPhone 17 Pro")
#   --states "<list>"       wire statuses, each with an optional :never for a
#                           widget that never synced (default: synced syncing
#                           starting attention error paused starting:never)
#   --languages "<list>"    any of en de es zh-Hans (default: all four)
#   --sizes "<list>"        text sizes, as `xcrun simctl ui <udid> content_size`
#                           names (default: large and accessibility-medium).
#                           On iOS 27.2 the widget drew every size up to large
#                           like large, and every accessibility size like
#                           accessibility-medium
#   --appearances "<list>"  light dark (default: light)
#   --derived-data <dir>    where the builds, logs and frames go (default: a
#                           folder under $TMPDIR)
#   --keep                  keep a simulator this script made
#   --redesign              build the app and the widget in the redesign's look
#                           (the build step adds DESIGN_REVISION_NEXT; default:
#                           the released look)
#
# Needs macOS with Xcode, XcodeGen, an iOS simulator runtime, and
# go/build/SyncBridge.xcframework (`cd go && make patch && make xcframework`).
# The place step finds SpringBoard's buttons by their English names, so it
# sets the simulator to English first.
#
# It cannot show: StandBy, the tinted and clear Home Screen styles, the Lock
# Screen's accessory widget, or a widget on a device. The fixture exists only
# in Debug builds for the simulator; nothing of it reaches a Release build.

set -u

STEPS="build place shots"
UDID=""
DEVICE="iPhone 17 Pro"
STATES="synced syncing starting attention error paused starting:never"
LANGUAGES="en de es zh-Hans"
SIZES="large accessibility-medium"
APPEARANCES="light"
DD="${TMPDIR:-/tmp}/vaultsync-widget-shots"
KEEP=0
REDESIGN=0
OUT=""

fail() { echo "widget-shots: $*" >&2; exit 1; }

while [ $# -gt 0 ]; do
    case "$1" in
        --only)
            case "${2:-}" in build | place | shots) STEPS=$2 ;; *) fail "--only takes build, place or shots" ;; esac
            shift 2 ;;
        --udid) UDID=$2; shift 2 ;;
        --device) DEVICE=$2; shift 2 ;;
        --states) STATES=$2; shift 2 ;;
        --languages) LANGUAGES=$2; shift 2 ;;
        --sizes) SIZES=$2; shift 2 ;;
        --appearances) APPEARANCES=$2; shift 2 ;;
        --derived-data) DD=$2; shift 2 ;;
        --keep) KEEP=1; shift ;;
        --redesign) REDESIGN=1; shift ;;
        -h | --help) sed -n '2,/^$/s/^# \{0,1\}//p' "$0"; exit 0 ;;
        -*) fail "unknown option $1" ;;
        *) [ -z "$OUT" ] || fail "one output folder only"; OUT=$1; shift ;;
    esac
done
step() { case " $STEPS " in *" $1 "*) return 0 ;; esac; return 1; }
if step shots; then
    [ -n "$OUT" ] || fail "usage: widget-shots.sh [options] <output folder>"
fi
if [ "$REDESIGN" = 1 ] && ! step build; then
    fail "--redesign needs the build step"
fi
if [ "$STEPS" = shots ] && [ -z "$UDID" ]; then
    fail "--only shots needs the --udid of a simulator whose widgets are placed"
fi

HERE=$(cd "$(dirname "$0")" && pwd) || exit 1
IOS=$(cd "$HERE/../.." && pwd) || exit 1
ROOT=$(cd "$IOS/.." && pwd) || exit 1
mkdir -p "$DD/logs" || exit 1
DD=$(cd "$DD" && pwd) || exit 1
LOGS="$DD/logs"
APP="$DD/app/Build/Products/Debug-iphonesimulator/VaultSync.app"
BUNDLE=eu.vaultsync.app
GROUP=group.eu.vaultsync.shared

for tool in xcodebuild xcrun xcodegen sips bc cmp; do
    command -v "$tool" >/dev/null 2>&1 || fail "$tool not found"
done

# --- build -------------------------------------------------------------------
# Signed to run locally: without a signature the widget gets no group
# container, and the app and the widget would not share the snapshot.
SIGNING="CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM= PROVISIONING_PROFILE_SPECIFIER="
if step build; then
    [ -d "$ROOT/go/build/SyncBridge.xcframework" ] ||
        fail "go/build/SyncBridge.xcframework is missing: cd go && make patch && make xcframework"
    echo "building VaultSync (log: $LOGS/app.log)"
    set --
    # $(inherited) is Xcode's and keeps the DEBUG condition.
    # shellcheck disable=SC2016
    [ "$REDESIGN" = 0 ] || set -- 'SWIFT_ACTIVE_COMPILATION_CONDITIONS=$(inherited) DESIGN_REVISION_NEXT'
    # shellcheck disable=SC2086 # SIGNING is a list of build settings
    (cd "$IOS" && xcodegen generate >/dev/null &&
        xcodebuild build -project VaultSync.xcodeproj -scheme VaultSync -configuration Debug \
            -sdk iphonesimulator -destination 'generic/platform=iOS Simulator' \
            -derivedDataPath "$DD/app" $SIGNING "$@" -quiet) > "$LOGS/app.log" 2>&1 ||
        fail "the app did not build; see $LOGS/app.log"
    echo "building the driver (log: $LOGS/driver.log)"
    # shellcheck disable=SC2086
    (cd "$HERE/driver" && xcodegen generate >/dev/null &&
        xcodebuild build-for-testing -project WidgetShots.xcodeproj -scheme WidgetShots \
            -destination 'generic/platform=iOS Simulator' -derivedDataPath "$DD/driver" $SIGNING -quiet) \
        > "$LOGS/driver.log" 2>&1 ||
        fail "the driver did not build; see $LOGS/driver.log"
fi
[ "$STEPS" = build ] && { echo "built into $DD"; exit 0; }

# --- the simulator -----------------------------------------------------------
MADE=0
if [ -z "$UDID" ]; then
    UDID=$(xcrun simctl create "VaultSync widget shots" "$DEVICE") || fail "no simulator of type $DEVICE"
    MADE=1
    echo "made simulator $UDID ($DEVICE)"
fi
FRAMES="$DD/frames-$UDID.txt"
cleanup() {
    xcrun simctl ui "$UDID" content_size large >/dev/null 2>&1
    xcrun simctl shutdown "$UDID" >/dev/null 2>&1
    if [ "$MADE" = 1 ] && [ "$KEEP" = 0 ]; then
        xcrun simctl delete "$UDID" >/dev/null 2>&1
    elif [ "$MADE" = 1 ]; then
        echo "kept simulator $UDID"
    fi
}
trap cleanup EXIT
trap 'exit 130' INT TERM

boot() {
    xcrun simctl bootstatus "$UDID" -b >/dev/null 2>&1 || fail "simulator $UDID did not boot"
    xcrun simctl status_bar "$UDID" override --time 9:41 --batteryState charged \
        --batteryLevel 100 --wifiBars 3 --cellularBars 4 >/dev/null 2>&1
}

# Sets the language and region and reboots, so SpringBoard and the widget
# draw in it.
use_language() {
    case $1 in
        en) locale=en_US ;;
        de) locale=de_DE ;;
        es) locale=es_ES ;;
        zh-Hans) locale=zh_CN ;;
        *) fail "unknown language $1" ;;
    esac
    boot
    if ! xcrun simctl spawn "$UDID" defaults write -g AppleLanguages -array "$1" ||
        ! xcrun simctl spawn "$UDID" defaults write -g AppleLocale -string "$locale"; then
        fail "could not set the language to $1"
    fi
    xcrun simctl shutdown "$UDID" >/dev/null 2>&1
    boot
}

# The widget-preview fixture writes the state's snapshot and asks the widget
# for a new timeline; under a fixture the app starts no engine, so nothing
# else writes one. Takes a state of --states; extra arguments go to the app.
# The stored snapshot is cleared first and awaited after the launch: a first
# launch after an install can take longer than a fixed wait.
show_state() {
    status=${1%%:*}
    last_sync=7
    case $1 in *:never) last_sync=never ;; esac
    shift
    duration=8
    [ "$status" = syncing ] && duration=0
    domain=$(snapshot_domain) || fail "VaultSync has no group container on $UDID"
    xcrun simctl spawn "$UDID" defaults delete "$domain" vaultsync.widget.snapshot >/dev/null 2>&1
    xcrun simctl launch --terminate-running-process "$UDID" "$BUNDLE" \
        -uiaudit-fixture widget-preview -hasCompletedOnboarding YES \
        -widget-preview-status "$status" -widget-preview-last-sync "$last_sync" \
        -widget-preview-duration "$duration" "$@" >/dev/null || fail "VaultSync did not launch"
    waited=0
    until stored_snapshot | grep -q "\"status\":\"$status\""; do
        waited=$((waited + 1))
        [ "$waited" -le 30 ] || fail "VaultSync stored no $status snapshot within 30 seconds"
        sleep 1
    done
    sleep 1
    xcrun simctl terminate "$UDID" "$BUNDLE" >/dev/null 2>&1
    sleep "${WIDGET_SHOTS_HOME_WAIT:-3}"
}

# The preferences domain of the group container the app and the widget share.
snapshot_domain() {
    group=$(xcrun simctl get_app_container "$UDID" "$BUNDLE" "$GROUP" 2>/dev/null) || return 1
    echo "$group/Library/Preferences/$GROUP"
}

# The snapshot the app last stored, read through the simulator's preferences
# daemon.
stored_snapshot() {
    domain=$(snapshot_domain) || return 0
    xcrun simctl spawn "$UDID" defaults read "$domain" vaultsync.widget.snapshot 2>/dev/null
}

# The state the stored snapshot holds, named as in --states (empty if none).
stored_state() {
    stored=$(stored_snapshot)
    stored_status=$(printf '%s' "$stored" | sed -n 's/.*"status":"\([^"]*\)".*/\1/p')
    [ -n "$stored_status" ] || return 0
    case $stored in
        *'"lastSyncTime":""'*) echo "$stored_status:never" ;;
        *) echo "$stored_status" ;;
    esac
}

# --- place -------------------------------------------------------------------
if step place; then
    [ -d "$APP" ] || fail "no app at $APP; run the build step first"
    XCTESTRUN=""
    for file in "$DD"/driver/Build/Products/*.xctestrun; do
        [ -f "$file" ] && XCTESTRUN=$file && break
    done
    [ -n "$XCTESTRUN" ] || fail "no driver in $DD/driver; run the build step first"
    echo "placing the widgets on $UDID (log: $LOGS/place.log)"
    use_language en
    xcrun simctl install "$UDID" "$APP" || fail "could not install $APP"
    show_state paused -widget-preview-files 0 -widget-preview-vaults 0
    rm -f "$FRAMES"
    rm -rf "$LOGS/place-steps"
    mkdir -p "$LOGS/place-steps"
    TEST_RUNNER_WIDGET_SHOTS_FRAMES="$FRAMES" TEST_RUNNER_WIDGET_SHOTS_STEPS="$LOGS/place-steps" \
        xcodebuild test-without-building -xctestrun "$XCTESTRUN" \
        -destination "platform=iOS Simulator,id=$UDID" \
        -only-testing:Driver/PlaceWidgets > "$LOGS/place.log" 2>&1 ||
        fail "the widgets could not be placed; see $LOGS/place.log and $LOGS/place-steps"
    [ -s "$FRAMES" ] || fail "the driver wrote no widget frames; see $LOGS/place.log"
    echo "frames: $(tr '\n' ' ' < "$FRAMES")"
fi
step shots || exit 0

# --- shots -------------------------------------------------------------------
[ -s "$FRAMES" ] || fail "no frames for $UDID in $DD; run the place step first"
# frames: "screen <width in points>", "small <x> <y> <w> <h>", "medium <x> <y> <w> <h>"
SCREEN_W=$(awk '$1 == "screen" { print $2 }' "$FRAMES")
SMALL=$(awk '$1 == "small" { print $2, $3, $4, $5 }' "$FRAMES")
MEDIUM=$(awk '$1 == "medium" { print $2, $3, $4, $5 }' "$FRAMES")
{ [ -n "$SCREEN_W" ] && [ -n "$SMALL" ] && [ -n "$MEDIUM" ]; } ||
    fail "incomplete frames in $FRAMES: $(cat "$FRAMES")"
mkdir -p "$OUT" || exit 1
OUT=$(cd "$OUT" && pwd) || exit 1

# Cuts one widget out of a screenshot: its frame in points, scaled to the
# screenshot's pixels, with a margin so a clipped edge shows.
crop() {
    shot=$1 x=$2 y=$3 w=$4 h=$5 target=$6
    scale=$(echo "scale=4; $(sips -g pixelWidth "$shot" | awk '/pixelWidth/ { print $2 }') / $SCREEN_W" | bc)
    margin=6
    px=$(echo "($x - $margin) * $scale" | bc | cut -d. -f1)
    py=$(echo "($y - $margin) * $scale" | bc | cut -d. -f1)
    pw=$(echo "($w + 2 * $margin) * $scale" | bc | cut -d. -f1)
    ph=$(echo "($h + 2 * $margin) * $scale" | bc | cut -d. -f1)
    sips -c "$ph" "$pw" --cropOffset "$py" "$px" "$shot" --out "$target" >/dev/null 2>&1 ||
        fail "could not crop $target"
}

SHOT="$DD/screen.png"
LAST="$DD/last-medium.png"
CHECK="$DD/check-medium.png"
# The widget as the Home Screen shows it now, the medium one into $CHECK.
take() {
    xcrun simctl io "$UDID" screenshot "$SHOT" >/dev/null 2>&1 || fail "no screenshot of $UDID"
    # shellcheck disable=SC2086 # a frame is four numbers
    crop "$SHOT" $MEDIUM "$CHECK"
}

boot
if ! step place; then
    xcrun simctl install "$UDID" "$APP" || fail "could not install $APP"
fi
take
cp "$CHECK" "$LAST" || fail "could not copy $CHECK"
# The widget shows what an earlier run stored: a first state equal to it may
# leave the picture as it is.
last_state=$(stored_state)
count=0
for language in $LANGUAGES; do
    use_language "$language"
    for appearance in $APPEARANCES; do
        xcrun simctl ui "$UDID" appearance "$appearance" || fail "unknown appearance $appearance"
        for size in $SIZES; do
            xcrun simctl ui "$UDID" content_size "$size" || fail "unknown text size $size"
            dir="$OUT/$language/$size/$appearance"
            mkdir -p "$dir"
            for state in $STATES; do
                show_state "$state"
                take
                # A new state has to change the picture; one that does not is
                # a widget still drawing the last snapshot, never a picture.
                if [ "$state" != "$last_state" ]; then
                    tries=0
                    while cmp -s "$CHECK" "$LAST"; do
                        tries=$((tries + 1))
                        [ "$tries" -le "${WIDGET_SHOTS_TRIES:-10}" ] ||
                            fail "the widget still shows the last state, not $state ($language, $size, $appearance); stored snapshot: $(stored_snapshot)"
                        sleep 1
                        take
                    done
                fi
                name=$(echo "$state" | tr ':' '-')
                cp "$CHECK" "$dir/$name-medium.png" || fail "could not save $dir/$name-medium.png"
                # shellcheck disable=SC2086
                crop "$SHOT" $SMALL "$dir/$name-small.png"
                cp "$CHECK" "$LAST" || fail "could not copy $CHECK"
                last_state=$state
                count=$((count + 2))
            done
            echo "saved $language $size $appearance"
        done
    done
done
echo "saved $count pictures in $OUT"
