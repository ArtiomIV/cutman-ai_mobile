#!/usr/bin/env bash
# Screenshots of the app's screens on the Mac's simulator, one per fixture.
#
#   scripts/mac-screenshots.sh <local folder> [fixture[:land][:big][:en] ...]
#
# Uses the Debug simulator build that scripts/mac-test.sh left in DerivedData
# (run that first, and never at the same time). Each fixture is a screen state
# loaded in memory with `-cutmanFixture <name>` (App/Fixtures, Debug only);
# `name:big` launches it with a large accessibility text size, `name:land`
# in landscape (`-cutmanLandscape YES`), `name:en` in English; the others are
# in Italian, whatever the simulator speaks. The PNGs
# go to ~/dev/logs/screenshots/<run>/ on the Mac and are copied to <local
# folder>. Without fixtures, every fixture is shot.
#
# Environment: CUTMAN_MAC_HOST (as in mac-test.sh, or from local.env),
# CUTMAN_SIM_NAME (default "iPhone 17").
set -euo pipefail

local_env="$(git rev-parse --show-toplevel 2>/dev/null)/local.env"
# shellcheck source=/dev/null
[ -f "$local_env" ] && . "$local_env"
mac_host="${CUTMAN_MAC_HOST:?set CUTMAN_MAC_HOST (user@host) or local.env}"
sim_name="${CUTMAN_SIM_NAME:-iPhone 17}"
[ $# -ge 1 ] || { echo "usage: $0 <local folder> [fixture[:land][:big][:en] ...]" >&2; exit 2; }
out="$1"
shift
if [ $# -eq 0 ]; then
    set -- notPaired scanner scannerRefused cameraDenied pairingWaiting pairingAccepted pairingRejected \
        pairingExpired paired pairedNotAssigned pairedNoEvent pairedUnreachable pairingLost longLabel \
        videos videosNotice videosEmpty transfers transfersStopped transfersLongName settings confirmUnpair \
        eveningMode toastRefused toastWorking removeConfirm unpairing hotspotByHand hotspotUnreachable hotspotRescan notPaired:big transfersStopped:big paired:big \
        toastRefused:big \
        cameraReady cameraRecording cameraFormat cameraInterrupted cameraInCall cameraHeat cameraLowSpace cameraNoRegia \
        cameraNoEvent cameraFast cameraPermissions cameraRefused cameraSettings cameraNoPhotos \
        cameraReady:land cameraRecording:land cameraFormat:land cameraInterrupted:land cameraHeat:land \
        cameraLowSpace:land cameraNoRegia:land cameraNoEvent:land cameraFast:land cameraPermissions:land cameraRefused:land \
        cameraSettings:land videos:land transfers:land paired:land pairedNoEvent:land settings:land scanner:land eveningMode:land \
        cameraReady:big cameraInterrupted:big cameraPermissions:big cameraSettings:big \
        cameraLUT cameraCompare cameraPRO cameraPROFrozen cameraPresets cameraPresetNew cameraPresetUndo \
        cameraCreate cameraImport cameraImportBad cameraAids cameraAidsLoud settingsLUT settingsPresets settingsLUTDelete \
        cameraLUT:land cameraCompare:land cameraPRO:land cameraPROFrozen:land cameraPresets:land cameraPresetNew:land \
        cameraPresetUndo:land cameraCreate:land cameraImport:land cameraImportBad:land cameraAids:land \
        cameraAidsLoud:land settingsLUT:land settingsPresets:land settingsLUTDelete:land \
        cameraLUTMissing cameraLUTMissing:land cameraLUT:big cameraPRO:big settingsPresets:big
fi
for fixture in "$@"; do
    [[ "$fixture" =~ ^[A-Za-z]+(:land)?(:big)?(:en)?$ ]] || { echo "bad fixture name: $fixture" >&2; exit 2; }
done
mkdir -p "$out"

run="$(date +%Y%m%d-%H%M%S)"
ssh -o BatchMode=yes "$mac_host" "bash -s -- $(printf '%q ' "$run" "$sim_name" "$@")" <<'REMOTE'
set -euo pipefail
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
run="$1"
sim_name="$2"
shift 2
app="$HOME/dev/DerivedData/cutman-ai_mobile/Build/Products/Debug-iphonesimulator/CutmanMobile.app"
bundle="com.artiomivanov.cutmanai"
dir="$HOME/dev/logs/screenshots/$run"
mkdir -p "$dir"
[ -d "$app" ] || { echo "no Debug simulator build: run scripts/mac-test.sh first" >&2; exit 1; }
if pgrep -x xcodebuild >/dev/null; then
    echo "xcodebuild is running: wait for it (one at a time on the Mac)" >&2
    exit 1
fi

# `|| true`: with no simulator booted grep finds nothing, which is not an error.
udid="$(xcrun simctl list devices booted | grep -F "$sim_name (" | head -n 1 | sed -E 's/.*\(([0-9A-F-]{36})\).*/\1/' || true)"
if [ -z "$udid" ]; then
    udid="$(xcrun simctl list devices available | grep -F "$sim_name (" | head -n 1 | sed -E 's/.*\(([0-9A-F-]{36})\).*/\1/')"
    [ -n "$udid" ] || { echo "no simulator named $sim_name" >&2; exit 1; }
    xcrun simctl boot "$udid"
    xcrun simctl bootstatus "$udid" >/dev/null
fi
xcrun simctl install "$udid" "$app"
xcrun simctl status_bar "$udid" override --time "21:04" --dataNetwork wifi --wifiBars 3 \
    --cellularMode notSupported --batteryState charged --batteryLevel 100

for fixture in "$@"; do
    name="${fixture%%:*}"
    args=(-cutmanFixture "$name")
    file="$name"
    if [[ "$fixture" == *:en ]]; then
        args+=(-AppleLanguages "(en)" -AppleLocale en_US)
        file="$file-en"
    else
        args+=(-AppleLanguages "(it)" -AppleLocale it_IT)
    fi
    if [[ "$fixture" == *:land* ]]; then
        args+=(-cutmanLandscape YES)
        file="$file-land"
    fi
    if [[ "$fixture" == *:big* ]]; then
        args+=(-UIPreferredContentSizeCategoryName UICTContentSizeCategoryAccessibilityL)
        file="$file-big"
    fi
    xcrun simctl terminate "$udid" "$bundle" >/dev/null 2>&1 || true
    xcrun simctl launch "$udid" "$bundle" "${args[@]}" >/dev/null
    # The camera's fixtures record and turn the screen first.
    case "$name" in camera*) sleep 6 ;; *) sleep 4 ;; esac
    xcrun simctl io "$udid" screenshot --type=png "$dir/$file.png" >/dev/null 2>&1
    echo "shot: $file"
done
xcrun simctl terminate "$udid" "$bundle" >/dev/null 2>&1 || true
xcrun simctl status_bar "$udid" clear
echo "dir: $dir"
REMOTE

scp -q "$mac_host:dev/logs/screenshots/$run/*.png" "$out/"
echo "copied to $out"
