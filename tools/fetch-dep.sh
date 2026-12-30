#!/usr/bin/env bash
# Dependency-Fetcher CLI: fetch/check/update/sync a pinned dependency.
#
#   fetch-dep.sh [--manifest PATH] [--root ROOT] [--dest PATH]
#                fetch|check|update-pin [COMMIT]|sync-head|check-head
#
# Defaults: manifest $ROOT/deps/dependency.pin, root derived from
# the manifest location (its parent dir's parent when the manifest
# lives in deps/, else the current directory).  Mutating commands
# (fetch/update-pin/sync-head) serialize on
# $ROOT/build/.fetch-dep.lock via flock when available.
# DFETCH_ALWAYS_UPDATE=1 (alias DBH_HARNESS_ALWAYS_UPDATE=1) makes
# check-head perform a sync instead of only prompting.
set -uo pipefail

LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../lib" && pwd)"
# shellcheck source=lib/dependency-fetcher.sh
source "$LIB_DIR/dependency-fetcher.sh"

MANIFEST=""
ROOT=""
DEST_OVERRIDE=""
while (( $# > 0 )); do
    case "$1" in
        --manifest) [[ $# -ge 2 ]] || { echo "fetch-dep: --manifest needs a value" >&2; exit 2; }; MANIFEST="$2"; shift 2 ;;
        --root) [[ $# -ge 2 ]] || { echo "fetch-dep: --root needs a value" >&2; exit 2; }; ROOT="$2"; shift 2 ;;
        --dest) [[ $# -ge 2 ]] || { echo "fetch-dep: --dest needs a value" >&2; exit 2; }; DEST_OVERRIDE="$2"; shift 2 ;;
        -h|--help) sed -n '2,16p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 0 ;;
        fetch|check|update-pin|sync-head|check-head) break ;;
        *) echo "fetch-dep: unknown argument: $1" >&2; exit 2 ;;
    esac
done
CMD="${1:-}"
[[ -n "$CMD" ]] || { echo "fetch-dep: missing command (fetch|check|update-pin|sync-head|check-head)" >&2; exit 2; }
shift

if [[ -z "$MANIFEST" ]]; then
    if [[ -n "$ROOT" ]]; then
        MANIFEST="$ROOT/deps/dependency.pin"
    else
        MANIFEST="$PWD/deps/dependency.pin"
    fi
fi
[[ -f "$MANIFEST" ]] || { echo "fetch-dep: manifest not found: $MANIFEST" >&2; exit 1; }
MANIFEST="$(cd "$(dirname "$MANIFEST")" && pwd)/$(basename "$MANIFEST")"
if [[ -z "$ROOT" ]]; then
    if [[ "$(basename "$(dirname "$MANIFEST")")" == "deps" ]]; then
        ROOT="$(cd "$(dirname "$MANIFEST")/.." && pwd)"
    else
        ROOT="$PWD"
    fi
else
    ROOT="$(cd "$ROOT" && pwd)"
fi

# Serialize mutating commands (parallel gate entries must not race
# the vendor swap).  Read-only commands skip the lock.
case "$CMD" in
    fetch|update-pin|sync-head)
        mkdir -p "$ROOT/build"
        exec 9>"$ROOT/build/.fetch-dep.lock"
        if command -v flock >/dev/null 2>&1; then flock 9 || true; fi
        ;;
    check-head)
        # check-head only mutates under always-update (handled in lib)
        if [[ "${DFETCH_ALWAYS_UPDATE:-}" == "1" || "${DBH_HARNESS_ALWAYS_UPDATE:-}" == "1" ]]; then
            mkdir -p "$ROOT/build"
            exec 9>"$ROOT/build/.fetch-dep.lock"
            if command -v flock >/dev/null 2>&1; then flock 9 || true; fi
        fi
        ;;
esac

case "$CMD" in
    fetch)
        dfetch_fetch "$MANIFEST" "$ROOT" "$DEST_OVERRIDE"
        ;;
    check)
        dfetch_check "$MANIFEST" "$ROOT" "$DEST_OVERRIDE"
        ;;
    update-pin)
        dfetch_update_pin "$MANIFEST" "$ROOT" "${1:-}"
        ;;
    sync-head)
        dfetch_sync_head "$MANIFEST" "$ROOT"
        ;;
    check-head)
        dfetch_check_head "$MANIFEST" "$ROOT"
        ;;
esac
