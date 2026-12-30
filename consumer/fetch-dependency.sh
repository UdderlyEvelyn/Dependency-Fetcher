#!/usr/bin/env bash
# CONSUMER TEMPLATE: copy to your project's tools/ as
# fetch-<dependency>.sh (or keep the name fetch-dependency.sh).
# Thin wrapper over Dependency-Fetcher's generic CLI, translating
# the historical flag spellings (--check-only, --update-pin, ...)
# to subcommands.  Dependency-Fetcher itself is located at
# $DFETCH_ROOT, else ../Dependency-Fetcher beside your project root.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DF_ROOT="${DFETCH_ROOT:-$ROOT/../Dependency-Fetcher}"
CLI="$DF_ROOT/tools/fetch-dep.sh"
if [[ ! -x "$CLI" ]]; then
    echo "fetch-dependency: Dependency-Fetcher not found at $DF_ROOT" >&2
    echo "fetch-dependency: clone it beside this repo or set DFETCH_ROOT" >&2
    exit 1
fi

cmd="fetch"
dest=""
extra=()
while (( $# > 0 )); do
    case "$1" in
        --check-only) cmd="check"; shift ;;
        --dest) [[ $# -ge 2 ]] || { echo "fetch-dependency: --dest needs a value" >&2; exit 2; }; dest="$2"; shift 2 ;;
        --update-pin) cmd="update-pin"; shift ;;
        --sync-head) cmd="sync-head"; shift ;;
        --check-head) cmd="check-head"; shift ;;
        -h|--help) sed -n '2,10p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 0 ;;
        -*) echo "fetch-dependency: unknown argument: $1" >&2; exit 2 ;;
        *) extra+=("$1"); shift ;;
    esac
done

args=(--root "$ROOT" --manifest "$ROOT/deps/dependency.pin")
[[ -n "$dest" ]] && args+=(--dest "$dest")
exec "$CLI" "${args[@]}" "$cmd" "${extra[@]}"
