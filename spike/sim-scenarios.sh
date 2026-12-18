#!/usr/bin/env bash
# M0 spike (T16.2), THROWAWAY: the simulator scenarios, with one command from
# Windows (Git Bash), like scripts/mac-test.sh:
#
#   spike/sim-scenarios.sh                       # every scenario
#   spike/sim-scenarios.sh happy wrongpin        # only these
#
# Scenarios: happy wrongpin background kill cancel address local gallery
# (the default set), plus `remote`, which sends to a spike server running on
# ANOTHER computer (for example the Windows regia) instead of the Mac:
#
#   SPIKE_REMOTE_HOST=<IP of the other computer> SPIKE_REMOTE_PIN=<pin> [SPIKE_REMOTE_MB=2048] \
#       spike/sim-scenarios.sh remote
#
# The Mac: CUTMAN_MAC_HOST (ssh target, user@host) and CUTMAN_MAC_REMOTE (git
# remote, default `mac`), from the environment or from the untracked
# `local.env` at the repository root (shared with scripts/mac-test.sh):
#
#   CUTMAN_MAC_HOST="${CUTMAN_MAC_HOST:-<user>@<Mac IP>}"
#
# `gallery` needs the photo fixtures that scripts/mac-test.sh puts in the
# simulator once; it grants the spike app photo access (its own TCC row).
#
# 1. pushes the current branch to the `mac` remote (refuses a dirty tree);
# 2. on the Mac: fast-forwards ~/dev/cutman-ai_mobile, builds the spike app
#    for the simulator and for generic/platform=iOS with signing off (own
#    DerivedData, warnings in spike code counted), and for every scenario starts a
#    fresh spike server (output in ~/dev/logs/spike/<run>/<scenario>/),
#    reinstalls the app (fresh container and background session), drives it
#    with launch arguments (`simctl launch ... --auto-...`), and checks the
#    server's events.csv and the app's spike-events.csv;
# 3. prints PASS/FAIL per scenario plus the evidence lines.
#
# The simulator is NOT the device: what each scenario proves is written in
# spike/RESULTS-simulator.md. Never erases or shuts down the simulator (the
# real app's tests keep their photo fixtures in it).
set -euo pipefail

repo_root="$(git rev-parse --show-toplevel)"
cd "$repo_root"
# shellcheck source=/dev/null
[ -f local.env ] && . ./local.env
mac_host="${CUTMAN_MAC_HOST:-}"
mac_remote="${CUTMAN_MAC_REMOTE:-mac}"
[ -n "$mac_host" ] || { echo "set CUTMAN_MAC_HOST (user@host of the Mac), or put it in local.env" >&2; exit 2; }
branch="$(git rev-parse --abbrev-ref HEAD)"
[[ "$branch" =~ ^[A-Za-z0-9._/-]+$ ]] || { echo "unsupported branch: $branch" >&2; exit 2; }
if [ -n "$(git status --porcelain)" ]; then
    git status --short >&2
    echo "sim-scenarios: commit first (the Mac runs the pushed commit)" >&2
    exit 2
fi
sha="$(git rev-parse HEAD)"
scenarios="${*:-happy wrongpin background kill cancel address local gallery}"
for s in $scenarios; do
    [[ "$s" =~ ^(happy|wrongpin|background|kill|cancel|address|local|gallery|remote)$ ]] || { echo "unknown scenario: $s" >&2; exit 2; }
done
remote_host="${SPIKE_REMOTE_HOST:-}"
remote_pin="${SPIKE_REMOTE_PIN:-}"
remote_mb="${SPIKE_REMOTE_MB:-2048}"
if [[ " $scenarios " == *" remote "* ]]; then
    [[ "$remote_host" =~ ^[A-Za-z0-9._-]+$ && "$remote_pin" =~ ^[A-Za-z0-9_-]{43}$ && "$remote_mb" =~ ^[0-9]+$ ]] ||
        { echo "remote needs SPIKE_REMOTE_HOST and SPIKE_REMOTE_PIN (43 chars)" >&2; exit 2; }
fi
git push --quiet "$mac_remote" "$branch"

ssh -o BatchMode=yes -o ServerAliveInterval=30 -o ServerAliveCountMax=10 "$mac_host" \
    "bash -s -- $(printf '%q ' "$branch" "$sha" "$scenarios" "${remote_host:--}" "${remote_pin:--}" "$remote_mb")" <<'REMOTE'
set -uo pipefail
branch="$1"; sha="$2"; scenarios="$3"; remote_host="$4"; remote_pin="$5"; remote_mb="$6"
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
repo="$HOME/dev/cutman-ai_mobile"
uv="$HOME/.local/bin/uv"
derived="$HOME/dev/DerivedData/cutman-spike"
bundle="com.artiomivanov.cutmanai.spike"
port=8711

if pgrep -x xcodebuild >/dev/null || [ -d "$HOME/dev/logs/mac-test.lock" ]; then
    echo "sim-scenarios: the Mac is busy (xcodebuild or mac-test running), try later" >&2
    exit 75
fi
cd "$repo" || exit 1
git fetch --quiet origin && git checkout --quiet "$branch" && git merge --ff-only --quiet "origin/$branch" || exit 1
[ "$(git rev-parse HEAD)" = "$sha" ] || { echo "Mac HEAD is not $sha" >&2; exit 1; }

run_dir="$HOME/dev/logs/spike/$(date +%Y%m%d-%H%M%S)-${sha:0:7}"
mkdir -p "$run_dir"
echo "logs: $run_dir"

# --- build ---
(cd spike/app && "$HOME/tools/xcodegen/xcodegen/bin/xcodegen" generate --spec project.yml -q) || exit 1
xcodebuild build -project spike/app/CutmanSpike.xcodeproj -scheme CutmanSpike \
    -destination 'platform=iOS Simulator,name=iPhone 17,OS=26.3.1' \
    -derivedDataPath "$derived" >"$run_dir/build.log" 2>&1 || { tail -30 "$run_dir/build.log"; exit 1; }
xcodebuild build -project spike/app/CutmanSpike.xcodeproj -scheme CutmanSpike \
    -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO \
    -derivedDataPath "$derived" >"$run_dir/build-device.log" 2>&1 || { tail -30 "$run_dir/build-device.log"; exit 1; }
ours="$(cat "$run_dir/build.log" "$run_dir/build-device.log" | grep -E 'warning:' | grep '/spike/' | sort -u | wc -l | tr -d ' ')"
echo "build: simulator ok, generic/platform=iOS (signing off) ok, warnings in spike code: $ours"
app="$derived/Build/Products/Debug-iphonesimulator/CutmanSpike.app"

udid="$(xcrun simctl list devices booted | grep -m1 'iPhone 17 (' | sed -E 's/.*\(([0-9A-F-]{36})\).*/\1/')"
if [ -z "$udid" ]; then
    udid="$(xcrun simctl list devices available | grep -m1 'iPhone 17 (' | sed -E 's/.*\(([0-9A-F-]{36})\).*/\1/')"
    xcrun simctl boot "$udid" 2>/dev/null || true
    xcrun simctl bootstatus "$udid" -b >/dev/null
fi
lan_ip="$(ipconfig getifaddr en0 || ipconfig getifaddr en1 || true)"
local_name="$(scutil --get LocalHostName).local"
echo "simulator $udid, Mac LAN IP $lan_ip, $local_name"

server_pid=""
stop_server() {
    if [ -n "$server_pid" ]; then
        kill -INT "$server_pid" 2>/dev/null
        sleep 1
        pkill -f "spike_server.py --port $port" 2>/dev/null
        server_pid=""
    fi
}
trap stop_server EXIT

# start_server DIR [options...]
start_server() {
    local dir="$1"; shift
    pkill -f "spike_server.py --port $port" 2>/dev/null; sleep 0.5
    mkdir -p "$dir"
    "$uv" run spike/server/spike_server.py --port "$port" --dir "$dir/server" "$@" >"$dir/server.log" 2>&1 &
    server_pid=$!
    for _ in $(seq 1 60); do
        grep -q '^pin' "$dir/server.log" 2>/dev/null && break
        sleep 0.5
    done
    pin="$(grep -m1 '^pin' "$dir/server.log" | awk '{print $3}')"
    [ -n "$pin" ] || { echo "server did not start"; cat "$dir/server.log"; return 1; }
}

reset_app() {
    xcrun simctl terminate "$udid" "$bundle" >/dev/null 2>&1
    xcrun simctl uninstall "$udid" "$bundle" >/dev/null 2>&1
    xcrun simctl install "$udid" "$app"
}

launch() { xcrun simctl launch "$udid" "$bundle" "$@" >/dev/null; }

app_csv() { echo "$(xcrun simctl get_app_container "$udid" "$bundle" data)/Documents/spike-events.csv"; }

# wait_server EVENT DIR SECONDS
wait_server() {
    local end=$((SECONDS + $3))
    while [ $SECONDS -lt $end ]; do
        awk -F, -v e="$1" '$3 == e' "$2/server/events.csv" 2>/dev/null | grep -q . && return 0
        sleep 1
    done
    return 1
}

sev() { awk -F, -v e="$1" '$3 == e' "$2/server/events.csv" 2>/dev/null | wc -l | tr -d ' '; }
aev() { awk -F, -v e="$1" '$5 == e' "$2/app.csv" 2>/dev/null | wc -l | tr -d ' '; }
agrep() { awk -F, -v e="$1" '$5 == e' "$2/app.csv" 2>/dev/null | cut -d, -f3- | cut -c1-230; }

collect() {
    cp "$(app_csv)" "$1/app.csv" 2>/dev/null || true
    grep -E 'PART|UPLOAD|TLS handshake failed|OPEN|refused|ABORTED' "$1/server.log" | sed 's/^/    server: /' | tail -n "${2:-12}"
}

# The spike app's photo access, written as the system writes a user's
# «Consenti accesso completo» (same fix as scripts/mac-test.sh: `simctl
# privacy grant` alone leaves a row tccd reads as "not determined").
grant_photos_spike() {
    local db="$HOME/Library/Developer/CoreSimulator/Devices/$udid/data/Library/TCC/TCC.db"
    xcrun simctl privacy "$udid" grant photos "$bundle" || return 1
    sqlite3 "$db" "UPDATE access SET auth_value = 2, auth_reason = 2, auth_version = 2
        WHERE service = 'kTCCServicePhotos' AND client = '$bundle';" || return 1
    [ "$(sqlite3 "$db" "SELECT auth_value || '/' || auth_version FROM access
        WHERE service = 'kTCCServicePhotos' AND client = '$bundle';")" = "2/2" ] || return 1
    xcrun simctl spawn "$udid" launchctl stop com.apple.tccd
}

# wait_app EVENT PATTERN SECONDS: until the app's log has EVENT with PATTERN
wait_app() {
    local end=$((SECONDS + $3)) csv
    while [ $SECONDS -lt $end ]; do
        csv="$(app_csv)"
        awk -F, -v e="$1" '$5 == e' "$csv" 2>/dev/null | grep -q -- "$2" && return 0
        sleep 5
    done
    return 1
}

results=""
verdict() { # NAME RC TEXT
    local s=PASS; [ "$2" -eq 0 ] || s=FAIL
    results="$results$(printf '%-11s %s  %s' "$1" "$s" "$3")"$'\n'
    echo ">>> $1: $s  $3"
}

wrong_pin="AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"

for scenario in $scenarios; do
    dir="$run_dir/$scenario"
    echo
    echo "================ $scenario ================"
    case "$scenario" in
    happy)
        start_server "$dir" || continue
        reset_app
        launch --set-host 127.0.0.1 --set-port $port --set-pin "$pin" --set-part-mb 64 \
            --auto-test-connection --auto-synthetic-mb 400
        wait_server upload_complete "$dir" 120; rc=$?
        sleep 3; collect "$dir"
        ok=$(agrep challenge_bg "$dir" | grep -c ',ok,')
        failed=$(aev part_failed "$dir")
        [ $rc -eq 0 ] && [ "$ok" -ge 1 ] && [ "$failed" -eq 0 ] && r=0 || r=1
        verdict happy $r "400 MiB / 64 MiB parts: complete=$([ $rc -eq 0 ] && echo yes || echo no), bg challenges ok=$ok, parts failed=$failed, TLS handshakes=$(sev tls_ok "$dir")"
        ;;
    wrongpin)
        start_server "$dir" --throttle-mbps 1 --no-keepalive || continue
        reset_app
        # 1) a wrong pin: the foreground test is refused, nothing is opened
        launch --set-host 127.0.0.1 --set-port $port --set-pin "$wrong_pin" --auto-test-connection
        sleep 4
        # 2) right pin, then the pin changes while parts are in flight: the
        #    next NEW connection (no keep-alive) must be refused by the delegate
        xcrun simctl terminate "$udid" "$bundle" >/dev/null 2>&1
        launch --set-pin "$pin" --set-part-mb 16 --auto-synthetic-mb 200 \
            --auto-set-pin "$wrong_pin" --auto-set-pin-after 9
        sleep 40
        cp "$(app_csv)" "$dir/app.csv"
        refused_fg=$(agrep challenge_fg "$dir" | grep -c 'refused: pin mismatch')
        refused_bg=$(agrep challenge_bg "$dir" | grep -c 'pin mismatch')
        failed=$(aev part_failed "$dir")
        tls_failed=$(sev tls_failed "$dir")
        echo "  app: $(agrep challenge_fg "$dir" | grep 'pin mismatch' | head -1)"
        agrep challenge_bg "$dir" | grep 'mismatch' | head -2 | sed 's/^/  app: /'
        agrep part_failed "$dir" | head -2 | sed 's/^/  app: /'
        # 3) right pin again + «Riprendi»: the missing parts go
        xcrun simctl terminate "$udid" "$bundle" >/dev/null 2>&1
        launch --set-pin "$pin" --auto-resume
        wait_server upload_complete "$dir" 120; rc=$?
        sleep 3; collect "$dir" 6
        [ "$refused_fg" -ge 1 ] && [ "$refused_bg" -ge 1 ] && [ "$failed" -ge 1 ] && [ $rc -eq 0 ] && r=0 || r=1
        verdict wrongpin $r "fg challenges refused for pin mismatch=$refused_fg, bg challenges refused=$refused_bg, parts failed=$failed, server TLS failures=$tls_failed, complete after Riprendi=$([ $rc -eq 0 ] && echo yes || echo no)"
        ;;
    background)
        start_server "$dir" --throttle-mbps 2 --no-keepalive || continue
        reset_app
        launch --set-host 127.0.0.1 --set-port $port --set-pin "$pin" --set-part-mb 16 --auto-synthetic-mb 200
        sleep 6
        xcrun simctl launch "$udid" com.apple.Preferences >/dev/null   # our app goes to the background
        t_bg=$(($(date +%s) * 1000))
        wait_server upload_complete "$dir" 240; rc=$?
        sleep 2; collect "$dir" 6
        bg=$(agrep challenge_bg "$dir" | grep -c 'app background')
        gap=$(awk -F, '$5 == "resumed_after_gap" && $4 == "background"' "$dir/app.csv" | wc -l | tr -d ' ')
        after=$(awk -F, -v t="$t_bg" '$3 == "part_ok" && $1 > t' "$dir/server/events.csv" | wc -l | tr -d ' ')
        echo "  app events while in background: $(awk -F, '$4 == "background"' "$dir/app.csv" | wc -l | tr -d ' '), launches: $(cut -d, -f3 "$dir/app.csv" | sort -u | grep -vc launch)"
        launch >/dev/null 2>&1   # back to the foreground
        [ $rc -eq 0 ] && [ "$after" -ge 1 ] && [ "$bg" -ge 1 ] && [ "$gap" -ge 1 ] && r=0 || r=1
        verdict background $r "parts received after backgrounding=$after, challenges answered with app in background=$bg, suspensions seen in background (resumed_after_gap)=$gap, complete=$([ $rc -eq 0 ] && echo yes || echo no)"
        ;;
    kill)
        start_server "$dir" --throttle-mbps 2 --no-keepalive || continue
        reset_app
        launch --set-host 127.0.0.1 --set-port $port --set-pin "$pin" --set-part-mb 16 --auto-synthetic-mb 200
        sleep 7
        xcrun simctl terminate "$udid" "$bundle"
        t_kill=$(($(date +%s) * 1000))
        echo "  app terminated (simctl terminate) at $t_kill"
        wait_server upload_complete "$dir" 150; rc_bg=$?
        after=$(awk -F, -v t="$t_kill" '$3 == "part_ok" && $1 > t' "$dir/server/events.csv" | wc -l | tr -d ' ')
        cp "$(app_csv)" "$dir/app.csv"
        launches=$(cut -d, -f3 "$dir/app.csv" | grep -v launch | sort -u | wc -l | tr -d ' ')
        bg_launch=$(aev bg_events_launch "$dir")
        echo "  after kill: server parts=$after, app launches=$launches, handleEventsForBackgroundURLSession=$bg_launch"
        if [ $rc_bg -ne 0 ]; then
            launch --auto-resume
            wait_server upload_complete "$dir" 150; rc=$?
        else
            rc=0
        fi
        sleep 2; collect "$dir" 6
        [ $rc_bg -eq 0 ] && r=0 || r=1   # «Riprendi» needed = the system did not carry on alone
        verdict kill $r "after simctl terminate: parts kept arriving=$after, app relaunched by the system=$([ "$launches" -gt 1 ] && echo yes || echo no), complete without Riprendi=$([ $rc_bg -eq 0 ] && echo yes || echo no), complete in the end=$([ $rc -eq 0 ] && echo yes || echo no)"
        ;;
    cancel)
        start_server "$dir" --throttle-mbps 2 || continue
        reset_app
        launch --set-host 127.0.0.1 --set-port $port --set-pin "$pin" --set-part-mb 16 --auto-synthetic-mb 200 \
            --auto-cancel-all-after 12 --auto-exit-after 13
        sleep 16
        xcrun simctl terminate "$udid" "$bundle" >/dev/null 2>&1
        before=$(sev part_ok "$dir")
        launch --auto-resume
        wait_server upload_complete "$dir" 150; rc=$?
        sleep 2; collect "$dir" 8
        agrep resume_plan "$dir" | sed 's/^/  app: /'
        total=$(sev part_ok "$dir"); dup=$(sev part_duplicate "$dir")
        parts=$(awk -F, '$3 == "upload_open"' "$dir/server/events.csv" | grep -oE 'part_count=[0-9]+' | cut -d= -f2)
        [ $rc -eq 0 ] && [ "$total" = "$parts" ] && [ "$dup" -eq 0 ] && r=0 || r=1
        verdict cancel $r "all tasks cancelled + exit after $before/$parts parts; Riprendi -> complete=$([ $rc -eq 0 ] && echo yes || echo no), parts accepted once each ($total/$parts), duplicates=$dup"
        ;;
    address)
        [ -n "$lan_ip" ] || { verdict address 1 "no LAN IP on the Mac"; continue; }
        start_server "$dir" --throttle-mbps 2 || continue
        reset_app
        launch --set-host 127.0.0.1 --set-port $port --set-pin "$pin" --set-part-mb 16 --auto-synthetic-mb 200 \
            --auto-change-host "$lan_ip" --auto-change-after 14
        wait_server upload_complete "$dir" 180; rc=$?
        sleep 2; collect "$dir" 8
        agrep address_changed "$dir" | sed 's/^/  app: /'
        agrep resume_plan "$dir" | sed 's/^/  app: /'
        via_lan=$(awk -F, -v ip="$lan_ip" '$3 == "part_ok" && $4 == ip' "$dir/server/events.csv" | wc -l | tr -d ' ')
        via_lo=$(awk -F, '$3 == "part_ok" && $4 == "127.0.0.1"' "$dir/server/events.csv" | wc -l | tr -d ' ')
        [ $rc -eq 0 ] && [ "$via_lan" -ge 1 ] && r=0 || r=1
        verdict address $r "127.0.0.1 -> $lan_ip mid-transfer: parts via old=$via_lo, via new=$via_lan, complete=$([ $rc -eq 0 ] && echo yes || echo no)"
        ;;
    local)
        start_server "$dir" || continue
        reset_app
        launch --set-host "$local_name" --set-port $port --set-pin "$pin" --set-part-mb 16 \
            --auto-test-connection --auto-synthetic-mb 100
        wait_server upload_complete "$dir" 120; rc=$?
        sleep 2; collect "$dir" 4
        verdict local $rc "host $local_name: complete=$([ $rc -eq 0 ] && echo yes || echo no)"
        ;;
    gallery)
        manifest="$HOME/Library/Developer/CoreSimulator/Devices/$udid/data/cutman-photo-fixtures.tsv"
        if [ ! -s "$manifest" ]; then
            verdict gallery 1 "no photo fixtures in the simulator (run scripts/mac-test.sh once)"
            continue
        fi
        start_server "$dir" || continue
        reset_app
        grant_photos_spike >"$dir/grant.log" 2>&1 || { verdict gallery 1 "photo access not granted"; continue; }
        # 100 KiB parts: even the smallest fixture (~330 KB) spans >= 3 parts,
        # so the PhotoKit stream crosses part boundaries
        launch --set-host 127.0.0.1 --set-port $port --set-pin "$pin" --part-kb 100 --auto-send-latest-video
        wait_server upload_complete "$dir" 120; rc=$?
        sleep 2; collect "$dir" 4
        agrep prepared "$dir" | cut -c1-300 | sed 's/^/  app: /'
        got="$(ls "$dir/server" | grep -E '^[0-9a-f]{16}_' | head -1)"
        sha="$([ -n "$got" ] && shasum -a 256 "$dir/server/$got" | awk '{print $1}')"
        match="$(awk -F'\t' -v s="$sha" '$3 == s {print $1}' "$manifest")"
        original=$(agrep prepared "$dir" | grep -c 'original resource')
        nparts=$(awk -F, '$3 == "upload_open"' "$dir/server/events.csv" | grep -oE 'part_count=[0-9]+' | head -1 | cut -d= -f2)
        [ $rc -eq 0 ] && [ -n "$match" ] && [ "$original" -ge 1 ] && [ "${nparts:-0}" -ge 3 ] && r=0 || r=1
        verdict gallery $r "PhotoKit original: received ${got:-nothing} in ${nparts:-0} parts, sha256 equal to fixture ${match:-NONE}, path=$([ "$original" -ge 1 ] && echo 'original resource' || echo other)"
        rm -f "$dir/server/$got"
        ;;
    remote)
        mkdir -p "$dir"
        reset_app
        launch --set-host "$remote_host" --set-port $port --set-pin "$remote_pin" --set-part-mb 64 \
            --auto-test-connection --auto-synthetic-mb "$remote_mb"
        wait_app server_status 'complete,' 1500; rc=$?
        cp "$(app_csv)" "$dir/app.csv"
        for e in connection_test prepared upload_opened open_failed server_status; do agrep $e "$dir" | cut -c1-200 | sed 's/^/  app: /'; done
        first=$(awk -F, '$5 == "task_sending"' "$dir/app.csv" | head -1 | cut -d, -f1)
        last=$(awk -F, '$5 == "all_parts_sent"' "$dir/app.csv" | head -1 | cut -d, -f1)
        rate="-"
        [ -n "$first" ] && [ -n "$last" ] && rate=$(awk -v b=$((remote_mb * 1048576)) -v a="$first" -v z="$last" 'BEGIN { printf "%.1f", b / ((z - a) / 1000) / 1e6 }')
        verdict remote $rc "$remote_mb MiB to $remote_host: complete=$([ $rc -eq 0 ] && echo yes || echo no), parts failed=$(aev part_failed "$dir"), $rate MB/s (first part sent -> all parts sent)"
        ;;
    esac
    stop_server
    # keep the evidence (CSV, logs), not the received payloads (100-400 MB each)
    rm -f "$dir"/server/*.bin "$dir"/server/*.part
done

echo
echo "==================== spike simulator summary ===================="
printf '%s' "$results"
echo "logs: $run_dir"
REMOTE
