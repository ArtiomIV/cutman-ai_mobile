#!/usr/bin/env bash
# Full check of the iPhone app on the Mac, with one command from Windows (Git Bash):
#
#   scripts/mac-test.sh                 # clean build (default)
#   scripts/mac-test.sh --incremental   # reuse DerivedData and .build (faster,
#                                       # but warnings of unchanged files are
#                                       # not printed again, so the warning
#                                       # check is only trustworthy when clean)
#
# 1. pushes the current branch to the `mac` remote (refuses a dirty tree, so the
#    commit that is tested is exactly the local HEAD);
# 2. over SSH, on the Mac: fast-forwards the working copy to that commit,
#    `xcodegen generate`, `swift test` for every package, `xcodebuild test` on
#    the simulator (unit + UI tests), and a build for a real device with
#    signing disabled;
# 3. prints one summary line per step and exits non-zero if any step failed.
#
# Full logs, the .xcresult bundle and the exported screenshots stay on the Mac
# under ~/dev/logs/mac-test/<run>/ (the summary prints the path).
#
# Environment overrides: CUTMAN_MAC_HOST (ssh target), CUTMAN_MAC_REMOTE (git
# remote name), CUTMAN_SIM_DESTINATION (xcodebuild simulator destination).
set -euo pipefail

mac_host="${CUTMAN_MAC_HOST:-artiomlessioivanov@192.168.1.12}"
mac_remote="${CUTMAN_MAC_REMOTE:-mac}"
# The runtime is "iOS 26.3 (26.3.1)": xcodebuild matches OS= against the full
# version, so OS=26.3 finds no device.
sim_destination="${CUTMAN_SIM_DESTINATION:-platform=iOS Simulator,name=iPhone 17,OS=26.3.1}"

die() {
    echo "mac-test: $*" >&2
    exit 2
}

build_mode="clean"
for arg in "$@"; do
    case "$arg" in
        --incremental) build_mode="incremental" ;;
        -h | --help)
            sed -n '2,/^set -euo/p' "$0" | sed '$d'
            exit 0
            ;;
        *) die "unknown argument: $arg (see --help)" ;;
    esac
done

repo_root="$(git rev-parse --show-toplevel)" || die "not inside a git repository"
cd "$repo_root"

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

echo "mac-test: running on $mac_host ($build_mode build)"
# The remote script gets its inputs as positional arguments; they are plain
# words (branch name checked above, hex sha, destination quoted with printf %q).
set +e
ssh -o BatchMode=yes -o ServerAliveInterval=30 -o ServerAliveCountMax=10 "$mac_host" \
    "bash -s -- $(printf '%q ' "$branch" "$sha" "$sim_destination" "$build_mode")" <<'REMOTE'
set -uo pipefail

branch="$1"
sha="$2"
sim_destination="$3"
build_mode="$4"

export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
repo="$HOME/dev/cutman-ai_mobile"
xcodegen="$HOME/tools/xcodegen/xcodegen/bin/xcodegen"
derived_data="$HOME/dev/DerivedData/cutman-ai_mobile"
logs_root="$HOME/dev/logs/mac-test"
lock="$HOME/dev/logs/mac-test.lock"
packages="CutmanProtocol CutmanTransfer CutmanLibrary"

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
trap 'rm -rf "$lock"' EXIT

# Rule of the project: one xcodebuild at a time on this Mac (8 GB).
if pgrep -x xcodebuild >/dev/null; then
    echo "mac-test: another xcodebuild is running on the Mac, try again later" >&2
    exit 75
fi

run_dir="$logs_root/$(date +%Y%m%d-%H%M%S)-${sha:0:7}"
mkdir -p "$run_dir"
ln -sfn "$run_dir" "$logs_root/latest"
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
    "$@" >"$log" 2>&1
    step_rc=$?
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

# --- clean build: no cached objects, so every warning is printed again ---
if [ "$build_mode" = "clean" ]; then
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

# --- 3. package tests on the Mac host ---
for package in $packages; do
    log="$run_dir/swift-test-$package.log"
    step "swift test $package" "$log" swift test --package-path "Packages/$package"
    counts="$(grep -E 'Test run with [0-9]+ tests?' "$log" | tail -n 1 | sed -E 's/^.*(Test run with [0-9]+ tests?).*(passed|failed).*$/\1 \2/')"
    record "swift test $package" "$step_rc" "$step_seconds" "${counts:-no test count found}"
done

# --- 4. app unit + UI tests on the simulator ---
result_bundle="$run_dir/test.xcresult"
step "xcodebuild test (simulator)" "$run_dir/xcodebuild-test.log" \
    xcodebuild test \
    -project CutmanMobile.xcodeproj \
    -scheme CutmanMobile \
    -destination "$sim_destination" \
    -derivedDataPath "$derived_data" \
    -resultBundlePath "$result_bundle" \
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

# --- 5. build for a real device, signing disabled ---
step "xcodebuild build (device)" "$run_dir/xcodebuild-device.log" \
    xcodebuild build \
    -project CutmanMobile.xcodeproj \
    -scheme CutmanMobile \
    -destination 'generic/platform=iOS' \
    -derivedDataPath "$derived_data" \
    CODE_SIGNING_ALLOWED=NO
record "xcodebuild build (device)" "$step_rc" "$step_seconds" "generic/platform=iOS, CODE_SIGNING_ALLOWED=NO"

# --- warnings: ours (a path in the repo or one of our targets) vs the rest ---
all_warnings="$(warnings_in "$run_dir"/*.log)"
ours_pattern="$repo/|in target 'Cutman"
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
