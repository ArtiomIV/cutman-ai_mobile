#!/usr/bin/env bash
# Full check of the iPhone app on the Mac, with one command from Windows (Git Bash):
#
#   scripts/mac-test.sh                 # clean build (default)
#   scripts/mac-test.sh --incremental   # reuse DerivedData and .build (faster,
#                                       # but warnings of unchanged files are
#                                       # not printed again, so the warning
#                                       # check is only trustworthy when clean)
#   scripts/mac-test.sh --interop       # the same run, plus the interop tests
#                                       # against the REAL regia (see below)
#
# --interop: on the Mac, ~/dev/cutman-ai (a test copy of the server, nobody
# edits it) is reset to origin/$CUTMAN_SERVER_BRANCH (default dev) and
# its scripts/mobile_dev_server.py is started (the real app, a throwaway
# evening, an in-memory keyring, loopback only). Its JSON line goes to the
# tests as CUTMAN_INTEROP_HARNESS (to the simulator as
# TEST_RUNNER_CUTMAN_INTEROP_HARNESS); the interop suites must then RUN and
# pass, on macOS (swift test) and in the app on the simulator. The harness is
# always stopped at the end (its stdin is closed), even on failure. Without
# --interop those suites skip themselves and the run is hermetic.
#
# 1. pushes the current branch to the `mac` remote (refuses a dirty tree, so the
#    commit that is tested is exactly the local HEAD);
# 2. over SSH, on the Mac: fast-forwards the working copy to that commit,
#    `xcodegen generate`, `swift test` for every package (debug, then again
#    with `-c release`), the simulator's
#    photo library (test videos written with AVFoundation, added once with
#    `simctl addmedia`, photo access granted), `xcodebuild test` on the
#    simulator (unit + UI tests, PhotoKit tests included and required to
#    pass, not skip), a build for a real device with signing disabled, and
#    a Release build that must not contain the screen fixtures (Debug only);
# 3. prints one summary line per step and exits non-zero if any step failed.
#
# Full logs, the .xcresult bundle and the exported screenshots stay on the Mac
# under ~/dev/logs/mac-test/<run>/ (the summary prints the path).
#
# Environment: CUTMAN_MAC_HOST (ssh target, user@host; required, from the
# environment or from the untracked `local.env` at the repository root, e.g.
# `CUTMAN_MAC_HOST="${CUTMAN_MAC_HOST:-<user>@<Mac IP>}"`), CUTMAN_MAC_REMOTE
# (git remote name), CUTMAN_SIM_DESTINATION (xcodebuild simulator destination,
# `platform=iOS Simulator,name=<device>,OS=<runtime version>`).
set -euo pipefail

local_env="$(git rev-parse --show-toplevel 2>/dev/null)/local.env"
# shellcheck source=/dev/null
[ -f "$local_env" ] && . "$local_env"
mac_host="${CUTMAN_MAC_HOST:-}"
mac_remote="${CUTMAN_MAC_REMOTE:-mac}"
server_branch="${CUTMAN_SERVER_BRANCH:-dev}"
[[ "$server_branch" =~ ^[A-Za-z0-9._/-]+$ ]] || { echo "mac-test: bad CUTMAN_SERVER_BRANCH" >&2; exit 2; }
# The runtime is "iOS 26.3 (26.3.1)": xcodebuild matches OS= against the full
# version, so OS=26.3 finds no device.
sim_destination="${CUTMAN_SIM_DESTINATION:-platform=iOS Simulator,name=iPhone 17,OS=26.3.1}"

die() {
    echo "mac-test: $*" >&2
    exit 2
}

build_mode="clean"
interop="no"
for arg in "$@"; do
    case "$arg" in
        --incremental) build_mode="incremental" ;;
        --interop) interop="yes" ;;
        -h | --help)
            sed -n '2,/^set -euo/p' "$0" | sed '$d'
            exit 0
            ;;
        *) die "unknown argument: $arg (see --help)" ;;
    esac
done

repo_root="$(git rev-parse --show-toplevel)" || die "not inside a git repository"
cd "$repo_root"
[ -n "$mac_host" ] || die "set CUTMAN_MAC_HOST (user@host of the Mac), or put it in local.env"

branch="$(git rev-parse --abbrev-ref HEAD)"
[ "$branch" != "HEAD" ] || die "detached HEAD: check out a branch first"
[[ "$branch" =~ ^[A-Za-z0-9._/-]+$ ]] || die "unsupported branch name: $branch"
if [ -n "$(git status --porcelain)" ]; then
    git status --short >&2
    die "uncommitted changes: commit them first (the Mac tests the pushed commit only)"
fi
sha="$(git rev-parse HEAD)"

echo "mac-test: pushing $branch ($(git rev-parse --short HEAD)) to $mac_remote"
git push --quiet "$mac_remote" "$branch"

echo "mac-test: running on $mac_host ($build_mode build, interop: $interop)"
# The remote script gets its inputs as positional arguments; they are plain
# words (branch name checked above, hex sha, destination quoted with printf %q).
set +e
ssh -o BatchMode=yes -o ServerAliveInterval=30 -o ServerAliveCountMax=10 "$mac_host" \
    "bash -s -- $(printf '%q ' "$branch" "$sha" "$sim_destination" "$build_mode" "$interop" "$server_branch")" <<'REMOTE'
set -uo pipefail

branch="$1"
sha="$2"
sim_destination="$3"
build_mode="$4"
interop="$5"
server_branch="$6"

export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
repo="$HOME/dev/cutman-ai_mobile"
xcodegen="$HOME/tools/xcodegen/xcodegen/bin/xcodegen"
derived_data="$HOME/dev/DerivedData/cutman-ai_mobile"
logs_root="$HOME/dev/logs/mac-test"
lock="$HOME/dev/logs/mac-test.lock"
server_repo="$HOME/dev/cutman-ai"
uv="$HOME/.local/bin/uv"
packages="CutmanProtocol CutmanTransfer CutmanLibrary CutmanCamera CutmanAppModel"

mkdir -p "$logs_root"

# --- lock: one run at a time (mkdir is atomic; a dead owner's lock is stale) ---
take_lock() {
    if mkdir "$lock" 2>/dev/null; then
        echo $$ >"$lock/pid"
        return 0
    fi
    local owner
    owner="$(cat "$lock/pid" 2>/dev/null || true)"
    if [ -n "$owner" ] && kill -0 "$owner" 2>/dev/null; then
        echo "mac-test: another run is active on the Mac (pid $owner)" >&2
        return 1
    fi
    echo "mac-test: removing a stale lock (pid ${owner:-unknown})"
    rm -rf "$lock"
    mkdir "$lock" 2>/dev/null || return 1
    echo $$ >"$lock/pid"
}
take_lock || exit 75

# --- interruption: stop what runs, whatever ended the run ---
# Job control: every background job (a step's command, the harness) gets its
# own process group, so a whole tree (xcodebuild and its tests, uv and the
# server) can be stopped at once. Background jobs read /dev/null, never this
# script's stdin (it is the script itself, coming over ssh).
set -m
main_pid=$$
step_pid=""
# The process groups of this run's step and harness live in files of the
# RUN's folder ($run_dir/.step.pgid, .harness.pgid), never in the shared
# lock: a watcher (below) only ever touches its own run.
run_dir=""
# Stops the current step's command with all its children.
kill_step() {
    [ -n "$step_pid" ] || return 0
    kill -TERM -- "-$step_pid" 2>/dev/null
    local waited=0
    while kill -0 "$step_pid" 2>/dev/null && [ "$waited" -lt 5 ]; do
        sleep 1
        waited=$((waited + 1))
    done
    kill -KILL -- "-$step_pid" 2>/dev/null
    step_pid=""
    rm -f "$run_dir/.step.pgid"
}
on_signal() {
    # The ssh session may be gone: a write to it must not kill this shell
    # (SIGPIPE) before the cleanup. Stop first, say it after.
    trap '' PIPE
    kill_step
    echo "mac-test: interrupted, current step stopped" 2>/dev/null
    exit 130
}
trap on_signal INT TERM HUP

# --- the interop harness (only with --interop) ---
harness_pid=""
harness_line=""
harness_rc=""
# Closes the harness's stdin (its documented stop), waits, kills as a last resort.
stop_harness() {
    [ -n "$harness_pid" ] || return 0
    exec 7>&-
    local waited=0
    while kill -0 "$harness_pid" 2>/dev/null && [ "$waited" -lt 30 ]; do
        sleep 1
        waited=$((waited + 1))
    done
    if kill -0 "$harness_pid" 2>/dev/null; then
        echo "mac-test: the harness did not stop in 30 s, killing it"
        # Its own process group (set -m): uv and the server together.
        kill -TERM -- "-$harness_pid" 2>/dev/null
        waited=0
        while kill -0 "$harness_pid" 2>/dev/null && [ "$waited" -lt 5 ]; do
            sleep 1
            waited=$((waited + 1))
        done
        kill -KILL -- "-$harness_pid" 2>/dev/null
        wait "$harness_pid" 2>/dev/null
        harness_rc=124
    else
        wait "$harness_pid" 2>/dev/null
        harness_rc=${harness_rc:-$?}
    fi
    harness_pid=""
    rm -f "$run_dir/.harness.pgid"
}
# The lock is removed only while it is still this run's (pid file = $$).
release_lock() {
    [ "$(cat "$lock/pid" 2>/dev/null)" = "$main_pid" ] && rm -rf "$lock"
    return 0
}
watcher_pid=""
# The cleanup ignores TERM/INT/HUP: a second signal must not cut it short.
trap 'trap "" PIPE TERM INT HUP; kill_step; stop_harness; [ -n "$watcher_pid" ] && kill "$watcher_pid" 2>/dev/null; release_lock' EXIT

# Rule of the project: one xcodebuild at a time on this Mac (8 GB).
if pgrep -x xcodebuild >/dev/null; then
    echo "mac-test: another xcodebuild is running on the Mac, try again later" >&2
    exit 75
fi

run_dir="$logs_root/$(date +%Y%m%d-%H%M%S)-${sha:0:7}"
mkdir -p "$run_dir"
ln -sfn "$run_dir" "$logs_root/latest"

# Ctrl+C on Windows or a dropped network closes the ssh session: this script
# is then orphaned (parent pid 1). The watcher sends it ONE TERM (its trap
# stops the step and the harness, then exits). If it is still alive 45 s
# later, or if it is gone without its trap (kill -9), the watcher stops what
# THIS run left: the process groups in this run's folder, and the lock only
# while its pid file still names this run.
(
    termed_at=""
    leftovers() {
        local file
        for file in "$run_dir/.step.pgid" "$run_dir/.harness.pgid"; do
            [ -s "$file" ] && kill -KILL -- "-$(cat "$file")" 2>/dev/null
            rm -f "$file"
        done
        [ "$(cat "$lock/pid" 2>/dev/null)" = "$main_pid" ] && rm -rf "$lock"
    }
    while sleep 5; do
        if ! kill -0 "$main_pid" 2>/dev/null; then
            leftovers
            exit 0
        fi
        if [ -z "$termed_at" ]; then
            if [ "$(ps -o ppid= -p "$main_pid" | tr -d ' ')" = "1" ]; then
                kill -TERM "$main_pid" 2>/dev/null
                termed_at=$SECONDS
            fi
        elif [ $((SECONDS - termed_at)) -ge 45 ]; then
            kill -KILL "$main_pid" 2>/dev/null
            sleep 1
            leftovers
            exit 0
        fi
    done
) </dev/null >/dev/null 2>&1 &
watcher_pid=$!
disown "$watcher_pid"  # out of the job table: no «Terminated» line when it is stopped
# Keep the last 10 runs.
ls -1dt "$logs_root"/2*/ 2>/dev/null | tail -n +11 | while read -r old; do rm -rf "$old"; done

summary=""
failed=0

# record NAME RC SECONDS DETAILS
record() {
    local status="PASS"
    if [ "$2" -ne 0 ]; then
        status="FAIL"
        failed=1
    fi
    summary="$summary$(printf '%-28s %s %5ss  %s' "$1" "$status" "$3" "$4")"$'\n'
}

# step NAME LOGFILE COMMAND... : runs the command with its output in LOGFILE.
step_rc=0
step_seconds=0
step() {
    local name="$1" log="$2"
    shift 2
    local start=$SECONDS
    echo "==> $name"
    # fd 7 (the harness's stdin, with --interop) is not handed down: a
    # process left behind by a step must not keep the harness alive.
    if declare -F "$1" >/dev/null; then
        # A function of this script: in this shell (it sets variables).
        "$@" >"$log" 2>&1 7>&-
        step_rc=$?
    else
        # A command: in the background, in its own process group, so that
        # an interruption (trap above) can stop it with all its children.
        "$@" </dev/null >"$log" 2>&1 7>&- &
        step_pid=$!
        echo "$step_pid" >"$run_dir/.step.pgid"
        wait "$step_pid"
        step_rc=$?
        step_pid=""
        rm -f "$run_dir/.step.pgid"
    fi
    step_seconds=$((SECONDS - start))
    if [ "$step_rc" -ne 0 ]; then
        echo "---- last lines of $log"
        tail -n 40 "$log"
        echo "----"
    fi
}

# Every "warning:" line of the logs, without the timestamp that tools such as
# appintentsmetadataprocessor put in front (so repeats collapse).
warnings_in() {
    grep -hE '(^|[^[:alnum:]_])warning: ' "$@" 2>/dev/null |
        sed -E 's/^[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9:.]+ //; s/\[[0-9]+:[0-9]+\] / /' |
        sort -u
}

# --- 1. sync the working copy to the pushed commit ---
sync_repo() {
    cd "$repo" || return 1
    if [ -n "$(git status --porcelain)" ]; then
        echo "working copy on the Mac is dirty (nobody edits it by hand):"
        git status --short
        return 1
    fi
    git fetch --quiet origin || return 1
    if git show-ref --verify --quiet "refs/heads/$branch"; then
        git checkout --quiet "$branch" && git merge --ff-only --quiet "origin/$branch" || return 1
    else
        git checkout --quiet -b "$branch" --track "origin/$branch" || return 1
    fi
    local head
    head="$(git rev-parse HEAD)"
    if [ "$head" != "$sha" ]; then
        echo "Mac HEAD is $head, expected $sha"
        return 1
    fi
    echo "at $head"
}
step "sync $branch" "$run_dir/sync.log" sync_repo
record "sync" "$step_rc" "$step_seconds" "${sha:0:12}, $build_mode build"
if [ "$step_rc" -ne 0 ]; then
    printf '\n%s' "$summary"
    exit 1
fi
cd "$repo"

# --- interop: the real regia, started once for the whole run ---
start_harness() {
    # The server's test copy is shared: never reset it under a running pytest.
    if pgrep -f pytest >/dev/null; then
        echo "pytest is running on the Mac (the server's test copy is in use)"
        return 75
    fi
    # Nobody edits it by hand: tracked changes there are not ours to drop.
    if [ -n "$(git -C "$server_repo" status --porcelain --untracked-files=no)" ]; then
        echo "the server's test copy has local changes, not resetting it:"
        git -C "$server_repo" status --short --untracked-files=no
        return 1
    fi
    git -C "$server_repo" fetch --quiet origin || return 1
    git -C "$server_repo" reset --quiet --hard "origin/$server_branch" || return 1
    echo "server at $(git -C "$server_repo" log --oneline -1)"
    local fifo="$run_dir/harness.stdin"
    rm -f "$fifo"
    mkfifo "$fifo" || return 1
    # The harness stops when its stdin closes: fd 7 holds the fifo open.
    (cd "$server_repo" && exec "$uv" run --quiet python scripts/mobile_dev_server.py \
        <"$fifo" >"$run_dir/harness.json" 2>"$run_dir/harness.log") &
    harness_pid=$!
    echo "$harness_pid" >"$run_dir/.harness.pgid"
    exec 7>"$fifo"
    local waited=0
    while [ ! -s "$run_dir/harness.json" ] && [ "$waited" -lt 300 ]; do
        kill -0 "$harness_pid" 2>/dev/null || { echo "the harness exited:"; tail -20 "$run_dir/harness.log"; return 1; }
        sleep 1
        waited=$((waited + 1))
    done
    harness_line="$(head -n 1 "$run_dir/harness.json")"
    [ -n "$harness_line" ] || { echo "no JSON line after 300 s"; tail -20 "$run_dir/harness.log"; return 1; }
    # Loopback only, in-memory keyring: anything else is not the harness we expect.
    printf '%s' "$harness_line" | grep -q '"main_url": "http://127.0.0.1:' || { echo "main_url is not loopback"; return 1; }
    printf '%s' "$harness_line" | grep -q '"keyring": "memory"' || { echo "keyring is not the in-memory one"; return 1; }
    printf '%s' "$harness_line" | grep -q '"hosts": \["127.0.0.1"\]' || { echo "hosts are not loopback only"; return 1; }
    echo "harness: $harness_line"
}
if [ "$interop" = "yes" ]; then
    # Called directly, not through `step`: `step` closes fd 7 for what it runs.
    echo "==> interop harness"
    harness_start=$SECONDS
    start_harness >"$run_dir/harness-start.log" 2>&1
    harness_start_rc=$?
    [ "$harness_start_rc" -eq 0 ] || tail -n 40 "$run_dir/harness-start.log"
    record "interop harness" "$harness_start_rc" "$((SECONDS - harness_start))" \
        "$(git -C "$server_repo" log --oneline -1 2>/dev/null | cut -c1-60)"
    if [ "$harness_start_rc" -ne 0 ]; then
        printf '\n%s' "$summary"
        exit 1
    fi
fi

# --- clean build: no cached objects, so every warning is printed again ---
if [ "$build_mode" = "clean" ]; then
    # Never pull the build folders from under a running SwiftPM build.
    if pgrep -f 'swift-build|swift-test|swiftpm-testing-helper' >/dev/null; then
        echo "mac-test: a SwiftPM build or test is running on the Mac, try again later" >&2
        exit 75
    fi
    rm -rf "$derived_data"
    for package in $packages; do
        rm -rf "Packages/$package/.build"
    done
fi

# --- 2. generate the Xcode project ---
step "xcodegen generate" "$run_dir/xcodegen.log" "$xcodegen" generate --spec project.yml
record "xcodegen generate" "$step_rc" "$step_seconds" ""
if [ "$step_rc" -ne 0 ]; then
    printf '\n%s' "$summary"
    exit 1
fi
if [ -n "$(git status --porcelain)" ]; then
    echo "xcodegen left tracked changes in the working copy:"
    git status --short
    record "clean tree after generate" 1 0 "see above"
fi

# --- the texts: every one in Italian and in English ---
step "texts in both languages" "$run_dir/texts.log" python3 scripts/check-texts.py
record "texts in both languages" "$step_rc" "$step_seconds" "$(tail -n 1 "$run_dir/texts.log" | cut -c1-60)"

step "no wide vectors" "$run_dir/vectors.log" bash scripts/check-vectors.sh
record "no wide vectors" "$step_rc" "$step_seconds" "$(tail -n 1 "$run_dir/vectors.log" | cut -c1-60)"

# --- 3. package tests on the Mac host ---
for package in $packages; do
    log="$run_dir/swift-test-$package.log"
    step "swift test $package" "$log" env CUTMAN_INTEROP_HARNESS="$harness_line" \
        swift test --package-path "Packages/$package"
    counts="$(grep -E 'Test run with [0-9]+ tests?' "$log" | tail -n 1 | sed -E 's/^.*(Test run with [0-9]+ tests?).*(passed|failed).*$/\1 \2/')"
    record "swift test $package" "$step_rc" "$step_seconds" "${counts:-no test count found}"
done
# The same tests built with optimizations: an optimizer-only miscompile or
# runtime crash (B5: Swift 6.2's task allocator) must not reach a Release
# app unseen. `-enable-testing` keeps `@testable import` working; no harness
# here, so the interop suites skip themselves (they ran above).
for package in $packages; do
    log="$run_dir/swift-release-$package.log"
    step "release test $package" "$log" \
        swift test -c release -Xswiftc -enable-testing --package-path "Packages/$package"
    counts="$(grep -E 'Test run with [0-9]+ tests?' "$log" | tail -n 1 | sed -E 's/^.*(Test run with [0-9]+ tests?).*(passed|failed).*$/\1 \2/')"
    record "release test $package" "$step_rc" "$step_seconds" "${counts:-no test count found}"
done

# --- 4. the simulator's photo library, for the PhotoKit tests ---
# The videos are added ONCE per simulator: a marker in the simulator's data
# folder keeps their manifest (erasing the simulator removes both). The
# library is never emptied by the tests, so they match videos by name, size
# and sha256 from the manifest, never by count.
photo_fixtures=""
photo_marker=""
# Full photo access for the app. `simctl privacy grant photos` alone is not
# enough on iOS 26.3: it writes a TCC row of auth_version 1, which tccd reads
# as "not determined" (and turns into "denied" at the next boot). The row is
# rewritten as the system writes a user's «Consenti accesso completo»
# (auth_value 2 = allowed, auth_reason 2 = user, auth_version 2), then tccd
# is restarted so it reads it again.
grant_photos() {
    local udid="$1" bundle="com.artiomivanov.cutmanai"
    local db="$HOME/Library/Developer/CoreSimulator/Devices/$udid/data/Library/TCC/TCC.db"
    xcrun simctl privacy "$udid" grant photos "$bundle" || return 1
    sqlite3 "$db" "UPDATE access SET auth_value = 2, auth_reason = 2, auth_version = 2
        WHERE service = 'kTCCServicePhotos' AND client = '$bundle';" || return 1
    local row
    row="$(sqlite3 "$db" "SELECT auth_value || '/' || auth_version FROM access
        WHERE service = 'kTCCServicePhotos' AND client = '$bundle';")"
    if [ "$row" != "2/2" ]; then
        echo "photo access row is '$row', expected 2/2"
        return 1
    fi
    xcrun simctl spawn "$udid" launchctl stop com.apple.tccd || return 1
    echo "photo access: full ($row)"
}
setup_photos() {
    local name os udid
    name="$(printf '%s' "$sim_destination" | sed -nE 's/.*name=([^,]+).*/\1/p')"
    os="$(printf '%s' "$sim_destination" | sed -nE 's/.*OS=([^,]+).*/\1/p')"
    # The device of that name on the runtime whose version is OS (JXA: every Mac has it).
    udid="$(osascript -l JavaScript -e '
function run(argv) {
    var devices = JSON.parse(argv[0]).devices, runtimes = JSON.parse(argv[1]).runtimes;
    for (var i = 0; i < runtimes.length; i++) {
        if (runtimes[i].version !== argv[3]) continue;
        var list = devices[runtimes[i].identifier] || [];
        for (var j = 0; j < list.length; j++) {
            if (list[j].name === argv[2] && list[j].isAvailable) return list[j].udid;
        }
    }
    return "";
}' "$(xcrun simctl list -j devices available)" "$(xcrun simctl list -j runtimes)" "$name" "$os")"
    if [ -z "$udid" ]; then
        echo "no available simulator '$name' with iOS $os"
        return 1
    fi
    echo "simulator $name, iOS $os: $udid"
    xcrun simctl bootstatus "$udid" -b || return 1
    photo_marker="$HOME/Library/Developer/CoreSimulator/Devices/$udid/data/cutman-photo-fixtures.tsv"
    if [ ! -s "$photo_marker" ]; then
        local out="$run_dir/photo-fixtures"
        swift scripts/make-test-videos.swift "$out" || return 1
        local file
        while IFS=$'\t' read -r file _ _; do
            xcrun simctl addmedia "$udid" "$out/$file" || return 1
        done <"$out/manifest.tsv"
        cp "$out/manifest.tsv" "$photo_marker" || return 1
        echo "added $(wc -l <"$photo_marker" | tr -d ' ') videos to the library"
    else
        echo "videos already in the library ($photo_marker)"
    fi
    grant_photos "$udid" || return 1
    photo_fixtures="$(awk -F '\t' 'NF == 3 { printf "%s%s:%s:%s", sep, $1, $2, $3; sep = ";" }' "$photo_marker")"
    [ -n "$photo_fixtures" ] || return 1
    echo "fixtures: $photo_fixtures"
}
step "simulator photo library" "$run_dir/photos.log" setup_photos
record "simulator photo library" "$step_rc" "$step_seconds" "$(grep -cE ':[0-9]+:' <<<"${photo_fixtures//;/$'\n'}" || true) videos"

# --- 5. app unit + UI tests on the simulator ---
# In Italian, whose texts they read; LanguageUITests launches in the others.
# xcodebuild passes TEST_RUNNER_<NAME> to the tests as <NAME>.
result_bundle="$run_dir/test.xcresult"
step "xcodebuild test (simulator)" "$run_dir/xcodebuild-test.log" \
    env TEST_RUNNER_CUTMAN_PHOTO_FIXTURES="$photo_fixtures" \
    TEST_RUNNER_CUTMAN_INTEROP_HARNESS="$harness_line" \
    xcodebuild test \
    -project CutmanMobile.xcodeproj \
    -scheme CutmanMobile \
    -destination "$sim_destination" \
    -derivedDataPath "$derived_data" \
    -resultBundlePath "$result_bundle" \
    -testLanguage it -testRegion IT \
    -parallel-testing-enabled NO
test_rc=$step_rc
test_seconds=$step_seconds
counts="no xcresult"
if [ -d "$result_bundle" ]; then
    json="$(xcrun xcresulttool get test-results summary --path "$result_bundle" --compact 2>/dev/null || true)"
    # Top-level counts are tests; per-device counts are runs (one per
    # argument of a parameterized Swift Testing test). Parsed with JXA,
    # which every Mac has.
    total="$(printf '%s' "$json" | grep -oE '"totalTestCount":[0-9]+' | grep -oE '[0-9]+$' || true)"
    counts="$(osascript -l JavaScript -e '
function run(argv) {
    var j = JSON.parse(argv[0]);
    var runs = 0;
    (j.devicesAndConfigurations || []).forEach(function (d) {
        runs += d.passedTests + d.failedTests + d.skippedTests;
    });
    return j.totalTestCount + " tests (" + runs + " runs): " + j.passedTests + " passed, " +
        j.failedTests + " failed, " + j.skippedTests + " skipped";
}' "$json" 2>/dev/null || echo "unreadable xcresult summary")"
    if [ "${total:-0}" = "0" ]; then
        test_rc=1
        counts="$counts (no tests ran)"
    fi
    xcrun xcresulttool export attachments --path "$result_bundle" \
        --output-path "$run_dir/attachments" >"$run_dir/attachments.log" 2>&1 || true
fi
record "xcodebuild test" "$test_rc" "$test_seconds" "$counts"
# The PhotoKit suite skips itself without fixtures: here it must have run.
if grep -q '✔ Suite "PhotoKit library on the simulator" passed' "$run_dir/xcodebuild-test.log"; then
    record "PhotoKit suite ran" 0 0 "passed on the simulator"
else
    record "PhotoKit suite ran" 1 0 "not run or not passed (see xcodebuild-test.log)"
fi

# --- interop: every interop suite must have RUN and passed, then the harness stops cleanly ---
if [ "$interop" = "yes" ]; then
    for check in \
        "swift-test-CutmanProtocol.log|Interop with the real regia (macOS)" \
        "swift-test-CutmanTransfer.log|Interop: the queue against the real regia (macOS)" \
        "swift-test-CutmanAppModel.log|Interop: the app's pairing flow against the real regia (macOS)" \
        "xcodebuild-test.log|Interop with the real regia (iOS, in the app)"; do
        log="${check%%|*}"
        suite="${check#*|}"
        if grep -q "Suite \"$suite\" passed" "$run_dir/$log"; then
            record "interop: ${suite:0:40}" 0 0 "passed"
        else
            record "interop: ${suite:0:40}" 1 0 "not run or not passed ($log)"
        fi
    done
    # What the interop tests compared (source vs delivered SHA-256), for the summary.
    interop_evidence="$(grep -h 'interop evidence:' "$run_dir"/swift-test-*.log "$run_dir/xcodebuild-test.log" 2>/dev/null |
        sed -E 's/^.*interop evidence: //' | sort -u)"
    stop_harness
    if [ "$harness_rc" = "0" ]; then
        record "interop harness stopped" 0 0 "exit 0 (stdin closed)"
    else
        record "interop harness stopped" 1 0 "exit ${harness_rc:-?} (harness.log)"
    fi
fi

# --- 6. build for a real device, signing disabled ---
step "xcodebuild build (device)" "$run_dir/xcodebuild-device.log" \
    xcodebuild build \
    -project CutmanMobile.xcodeproj \
    -scheme CutmanMobile \
    -destination 'generic/platform=iOS' \
    -derivedDataPath "$derived_data" \
    CODE_SIGNING_ALLOWED=NO
record "xcodebuild build (device)" "$step_rc" "$step_seconds" "generic/platform=iOS, CODE_SIGNING_ALLOWED=NO"

# --- the interop tests' code must never be in the app (only in its test bundle) ---
interop_absent() {
    local products="$derived_data/Build/Products" app hits found=0
    for app in "$products/Debug-iphoneos/CutmanMobile.app" "$products/Debug-iphonesimulator/CutmanMobile.app"; do
        [ -d "$app" ] || { echo "missing: $app"; return 1; }
        # Every file of the app (binary, debug dylib, frameworks), not PlugIns:
        # that is where the hosted test bundle lives.
        hits="$(find "$app" -path "$app/PlugIns" -prune -o -type f -print0 |
            xargs -0 grep -a -l -e RegiaHarness -e CUTMAN_INTEROP_HARNESS 2>/dev/null || true)"
        if [ -n "$hits" ]; then
            echo "interop code in the app: $hits"
            found=1
        else
            echo "clean: $app"
        fi
    done
    # Control: the same search does find it in the test bundle.
    local bundle="$products/Debug-iphonesimulator/CutmanMobile.app/PlugIns/CutmanMobileTests.xctest"
    if grep -r -a -q -e RegiaHarness "$bundle" 2>/dev/null; then
        echo "control: found in CutmanMobileTests.xctest"
    else
        echo "control failed: not found in $bundle"
        return 1
    fi
    return "$found"
}
step "interop code not in the app" "$run_dir/interop-absent.log" interop_absent
record "interop code not in the app" "$step_rc" "$step_seconds" "$(tail -n 1 "$run_dir/interop-absent.log" | cut -c1-60)"

# --- 7. Release build for a real device: the screen fixtures (App/Fixtures,
# `#if DEBUG`) must not be in it, while the Debug app has them (control) ---
step "xcodebuild build (Release)" "$run_dir/xcodebuild-release.log" \
    xcodebuild build \
    -project CutmanMobile.xcodeproj \
    -scheme CutmanMobile \
    -configuration Release \
    -destination 'generic/platform=iOS' \
    -derivedDataPath "$derived_data" \
    CODE_SIGNING_ALLOWED=NO
record "xcodebuild build (Release)" "$step_rc" "$step_seconds" "generic/platform=iOS, CODE_SIGNING_ALLOWED=NO"
fixtures_absent() {
    local products="$derived_data/Build/Products" release debug hits
    release="$products/Release-iphoneos/CutmanMobile.app"
    debug="$products/Debug-iphonesimulator/CutmanMobile.app"
    [ -d "$release" ] || { echo "missing: $release"; return 1; }
    # The fixtures' own type name: present only if their code is compiled in
    # (the launch-argument string could legitimately appear elsewhere).
    hits="$(find "$release" -type f -print0 | xargs -0 grep -a -l -e FixtureSeeder 2>/dev/null || true)"
    if [ -n "$hits" ]; then
        echo "fixtures in the Release app: $hits"
        return 1
    fi
    echo "clean: $release"
    if find "$debug" -path "$debug/PlugIns" -prune -o -type f -print0 | xargs -0 grep -a -q -e FixtureSeeder 2>/dev/null; then
        echo "control: found in the Debug app"
    else
        echo "control failed: not found in $debug"
        return 1
    fi
}
step "fixtures not in Release" "$run_dir/fixtures-absent.log" fixtures_absent
record "fixtures not in Release" "$step_rc" "$step_seconds" "$(tail -n 1 "$run_dir/fixtures-absent.log" | cut -c1-60)"

# --- warnings: ours (a path in the repo or one of our targets) vs the rest ---
all_warnings="$(warnings_in "$run_dir"/*.log)"
# A warning inside a macro expansion names its module, not a path: "@__swiftmacro_<len>Cutman...".
ours_pattern="$repo/|in target 'Cutman|@__swiftmacro_[0-9]+Cutman"
our_warnings="$(printf '%s\n' "$all_warnings" | grep -E "$ours_pattern" || true)"
other_warnings="$(printf '%s\n' "$all_warnings" | grep -vE "$ours_pattern" | grep -v '^$' || true)"
our_count="$(printf '%s' "$our_warnings" | grep -c . || true)"
other_count="$(printf '%s' "$other_warnings" | grep -c . || true)"
printf '%s\n' "$our_warnings" | grep -v '^$' >"$run_dir/warnings-ours.txt" || true
printf '%s\n' "$other_warnings" | grep -v '^$' >"$run_dir/warnings-other.txt" || true
if [ "$our_count" -ne 0 ]; then
    record "warnings in our code" 1 0 "$our_count (warnings-ours.txt)"
else
    record "warnings in our code" 0 0 "0"
fi

echo
echo "======================== mac-test summary ========================"
printf '%s' "$summary"
echo "other warnings (toolchain/Apple, not ours): $other_count (warnings-other.txt)"
if [ "$our_count" -ne 0 ]; then
    printf '%s\n' "$our_warnings"
fi
if [ "$other_count" -ne 0 ]; then
    printf '%s\n' "$other_warnings" | head -n 20
fi
if [ -n "${interop_evidence:-}" ]; then
    echo "interop evidence:"
    printf '%s\n' "$interop_evidence" | sed 's/^/  /'
fi
echo "logs: $run_dir"
if [ "$failed" -ne 0 ]; then
    echo "RESULT: FAILED"
    exit 1
fi
echo "RESULT: ALL GREEN"
REMOTE
rc=$?
set -e
exit "$rc"
