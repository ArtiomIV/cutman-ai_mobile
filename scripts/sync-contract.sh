#!/usr/bin/env bash
# Copies the server's API contract into this repo (Git Bash on Windows, or any
# bash). The server is the source of truth: never edit the copies by hand.
#
#   scripts/sync-contract.sh            # copy, then commit the result
#   scripts/sync-contract.sh --check    # exit 1 if the copies are stale
#
# Source: ../cutman-ai/mobile/{openapi.json,PROTOCOL.md,fixtures/*.json,fixtures/*.txt}
# (the .txt fixtures: the QR texts exactly as the server writes them)
# (override with CUTMAN_SERVER_REPO). Destinations, both mirrored exactly
# (a fixture the server no longer has is removed):
#   Contract/                                                      (for people)
#   Packages/CutmanProtocol/Tests/CutmanProtocolTests/Resources/Contract/
#                                                (for `swift test`, Bundle.module)
# Contract/SOURCE records the server commit the copy comes from.
set -euo pipefail

die() {
    echo "sync-contract: $*" >&2
    exit 2
}

mode="sync"
for arg in "$@"; do
    case "$arg" in
        --check) mode="check" ;;
        -h | --help)
            sed -n '2,/^set -euo/p' "$0" | sed '$d'
            exit 0
            ;;
        *) die "unknown argument: $arg (see --help)" ;;
    esac
done

repo_root="$(git rev-parse --show-toplevel)" || die "not inside a git repository"
server_repo="${CUTMAN_SERVER_REPO:-$repo_root/../cutman-ai}"
source_dir="$server_repo/mobile"
[ -f "$source_dir/openapi.json" ] || die "no contract at $source_dir"
[ -f "$source_dir/PROTOCOL.md" ] || die "no PROTOCOL.md at $source_dir"
[ -d "$source_dir/fixtures" ] || die "no fixtures at $source_dir"

server_sha="$(git -C "$server_repo" rev-parse HEAD)" || die "cannot read the server commit"
# The copy must match a commit: refuse a server tree whose contract has
# uncommitted changes.
if [ -n "$(git -C "$server_repo" status --porcelain -- mobile)" ]; then
    git -C "$server_repo" status --short -- mobile >&2
    die "the server contract has uncommitted changes: commit them in cutman-ai first"
fi

contract_dir="$repo_root/Contract"
resources_dir="$repo_root/Packages/CutmanProtocol/Tests/CutmanProtocolTests/Resources/Contract"

# Builds the expected tree of one destination in a temporary folder.
staging="$(mktemp -d)"
trap 'rm -rf "$staging"' EXIT
mkdir -p "$staging/fixtures"
cp "$source_dir/openapi.json" "$source_dir/PROTOCOL.md" "$staging/"
cp "$source_dir"/fixtures/*.json "$staging/fixtures/"
for text in "$source_dir"/fixtures/*.txt; do
    [ -f "$text" ] && cp "$text" "$staging/fixtures/"
done

if [ "$mode" = "check" ]; then
    stale=0
    for dest in "$contract_dir" "$resources_dir"; do
        if ! diff -r -q -x SOURCE "$staging" "$dest" >/dev/null 2>&1; then
            echo "stale: ${dest#"$repo_root"/}"
            diff -r -q -x SOURCE "$staging" "$dest" || true
            stale=1
        fi
    done
    recorded="$(cat "$contract_dir/SOURCE" 2>/dev/null || true)"
    if [ "$stale" -eq 0 ] && [ "$recorded" != "$server_sha" ]; then
        echo "note: same files, but Contract/SOURCE says ${recorded:-nothing}, server HEAD is $server_sha"
    fi
    if [ "$stale" -ne 0 ]; then
        echo "sync-contract: run scripts/sync-contract.sh and commit" >&2
        exit 1
    fi
    echo "sync-contract: up to date with $server_sha"
    exit 0
fi

for dest in "$contract_dir" "$resources_dir"; do
    rm -rf "$dest"
    mkdir -p "$dest"
    cp -R "$staging"/. "$dest"/
done
printf '%s\n' "$server_sha" >"$contract_dir/SOURCE"
count="$(find "$staging/fixtures" -name '*.json' -o -name '*.txt' | wc -l | tr -d ' ')"
echo "sync-contract: copied openapi.json, PROTOCOL.md and $count fixtures from $server_sha"
