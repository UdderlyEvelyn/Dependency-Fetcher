#!/usr/bin/env bash
# Dependency-Fetcher tests: simulated upstream repos (tree + file
# deps), pin/check/update/sync/check-head/always-update, tamper
# refusal, gitignore maintenance.  Temp dirs only; no network
# (URL path is exercised only if reachable, else skipped).
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
# shellcheck source=lib/dependency-fetcher.sh
source "$ROOT/lib/dependency-fetcher.sh"

fail=0
check() {
    local desc="$1"; shift
    if "$@" >/dev/null 2>&1; then echo "ok - $desc"; else echo "FAIL - $desc" >&2; fail=1; fi
}
check_not() {
    local desc="$1"; shift
    if "$@" >/dev/null 2>&1; then echo "FAIL (unexpected pass) - $desc" >&2; fail=1; else echo "ok - $desc"; fi
}
gitc() { git -C "$1" -c user.email=t@t -c user.name=t "${@:2}"; }

# --- simulated upstream tree dep ------------------------------------------------
UP="$TMP/upstream"
mkdir -p "$UP/lib" "$UP/tools"
gitc "$UP" init -q "$UP" 2>/dev/null || git init -q "$UP"
printf 'lib v1\n' > "$UP/lib/x.sh"
printf 'tool v1\n' > "$UP/tools/y.sh"
printf '.PHONY: check\ncheck:\n\t@true\n' > "$UP/Makefile"
gitc "$UP" add -A && gitc "$UP" commit -qm v1
C1="$(git -C "$UP" rev-parse HEAD)"
treehash() { (cd "$1" && find lib tools -type f -print0 | LC_ALL=C sort -z | xargs -0 -r sha256sum | sha256sum | cut -d' ' -f1); }
T1="$(treehash "$UP")"

CON="$TMP/consumer"
mkdir -p "$CON/deps"
cat > "$CON/deps/dependency.pin" <<EOF
DEP_NAME=widget
DEP_KIND=tree
DEP_COMMIT=$C1
DEP_TREE_SHA256=$T1
DEP_TARBALL_SHA256=
DEP_SOURCE_REPO=$UP
DEP_URL=
DEP_DEST=vendor/widget
DEP_HASH_PATHS=lib tools
DEP_VALIDATE_CMD=make check
DEP_GITIGNORE=1
EOF
CLI="$ROOT/tools/fetch-dep.sh"

check "fetch installs tree at pin" \
    bash -c '"$1" --root "$2" --manifest "$2/deps/dependency.pin" fetch >/dev/null 2>&1 && [[ -f "$2/vendor/widget/lib/x.sh" ]] && [[ "$(cat "$2/vendor/widget/.pin-commit")" == "$3" ]]' \
    _ "$CLI" "$CON" "$C1"
check "check passes fresh" "$CLI" --root "$CON" check
check "fetch gitignored the vendor dest (once)" \
    bash -c 'grep -qxF "/vendor/widget/" "$1/.gitignore" && [[ "$(grep -cxF "/vendor/widget/" "$1/.gitignore")" == 1 ]]' _ "$CON"
"$CLI" --root "$CON" fetch >/dev/null 2>&1
check "gitignore entry stays single after refetch" \
    bash -c '[[ "$(grep -cxF "/vendor/widget/" "$1/.gitignore")" == 1 ]]' _ "$CON"

echo "tampered" >> "$CON/vendor/widget/lib/x.sh"
check_not "check fails on tampered vendor tree" "$CLI" --root "$CON" check
"$CLI" --root "$CON" fetch >/dev/null 2>&1
check "refetch restores pinned tree" "$CLI" --root "$CON" check

# newer upstream commit: check-head prompts (3), plain fetch stays pinned
printf 'lib v2\n' > "$UP/lib/x.sh"
gitc "$UP" commit -qam v2
C2="$(git -C "$UP" rev-parse HEAD)"
rc=0; "$CLI" --root "$CON" check-head >/dev/null 2>&1 || rc=$?
check "check-head exits 3 when newer HEAD available" test "$rc" = 3
check "pin unchanged after check-head" \
    bash -c 'grep -qx "DEP_COMMIT=$1" "$2/deps/dependency.pin"' _ "$C1" "$CON"

# always-update: check-head upgrades to sync
check "always-update check-head syncs to HEAD" \
    env DFETCH_ALWAYS_UPDATE=1 "$CLI" --root "$CON" check-head
check "manifest advanced to v2 after always-update" \
    bash -c 'grep -qx "DEP_COMMIT=$1" "$2/deps/dependency.pin" && grep -q "lib v2" "$2/vendor/widget/lib/x.sh"' _ "$C2" "$CON"
check "check passes after sync" "$CLI" --root "$CON" check

# sync-head at HEAD is a no-op success
check "sync-head at HEAD is no-op success" "$CLI" --root "$CON" sync-head

# explicit rollback via update-pin to C1
check "update-pin rolls back to C1" "$CLI" --root "$CON" update-pin "$C1"
check "vendor back at v1 after rollback" \
    bash -c 'grep -q "lib v1" "$1/vendor/widget/lib/x.sh"' _ "$CON"

# non-descendant source refuses sync
UNR="$TMP/unrelated"; git init -q "$UNR"; gitc "$UNR" commit -q --allow-empty -m unrelated
DFETCH_SOURCE_REPO="$UNR" "$CLI" --root "$CON" sync-head >/dev/null 2>&1
rc=$?
check "sync-head refuses non-descendant HEAD" test "$rc" != 0
check "vendor unchanged after refused sync" "$CLI" --root "$CON" check

# tampered manifest hash: fetch refuses, vendor untouched/absent
BAD="$TMP/consumer-bad"; mkdir -p "$BAD/deps"
sed "s/^DEP_TREE_SHA256=.*/DEP_TREE_SHA256=0000000000000000000000000000000000000000000000000000000000000000/" \
    "$CON/deps/dependency.pin" > "$BAD/deps/dependency.pin"
check_not "fetch refuses when manifest tree hash lies" \
    "$CLI" --root "$BAD" fetch
check "refused fetch installs nothing" test ! -e "$BAD/vendor/widget/lib/x.sh"

# --- single-file dep --------------------------------------------------------------
UPF="$TMP/upstream-file"
mkdir -p "$UPF/lib"
git init -q "$UPF"
printf 'one.sh v1\n' > "$UPF/lib/one.sh"
gitc "$UPF" add -A && gitc "$UPF" commit -qm f1
F1="$(git -C "$UPF" rev-parse HEAD)"
FSHA1="$(sha256sum "$UPF/lib/one.sh" | cut -d' ' -f1)"
CONF="$TMP/consumer-file"; mkdir -p "$CONF/deps"
cat > "$CONF/deps/dependency.pin" <<EOF
DEP_NAME=onefile
DEP_KIND=file
DEP_COMMIT=$F1
DEP_FILE_SHA256=$FSHA1
DEP_SOURCE_REPO=$UPF
DEP_FILE=lib/one.sh
DEP_URL=
DEP_DEST=vendor/one.sh
DEP_GITIGNORE=0
EOF
check "file-mode fetch installs pinned file" \
    bash -c '"$1" --root "$2" fetch >/dev/null 2>&1 && grep -q "v1" "$2/vendor/one.sh"' _ "$CLI" "$CONF"
check "file-mode check passes" "$CLI" --root "$CONF" check
check "file-mode with DEP_GITIGNORE=0 writes no gitignore" \
    test ! -e "$CONF/.gitignore"
printf 'one.sh v2\n' > "$UPF/lib/one.sh"
gitc "$UPF" commit -qam f2
F2="$(git -C "$UPF" rev-parse HEAD)"
check "file-mode sync-head advances file + manifest" \
    bash -c '"$1" --root "$2" sync-head >/dev/null 2>&1 && grep -q "v2" "$2/vendor/one.sh" && grep -qx "DEP_COMMIT=$3" "$2/deps/dependency.pin"' \
    _ "$CLI" "$CONF" "$F2"

# legacy PP_/DBH_ key aliases parse identically
mkdir -p "$TMP/legacyalias/deps"
cp "$CONF/deps/dependency.pin" "$TMP/legacyalias/deps/dependency.pin"
sed -i 's/^DEP_/PP_/; s/DEP_FILE_SHA256/PP_SHA256/' "$TMP/legacyalias/deps/dependency.pin"
sed -i 's|vendor/one.sh|vendor/one.sh|' "$TMP/legacyalias/deps/dependency.pin"
check "legacy PP_-prefixed manifest parses and checks" \
    bash -c 'source "$1/lib/dependency-fetcher.sh"; dfetch_parse_pin "$2/deps/dependency.pin" && [[ "$DEP_KIND" == file && "$DEP_COMMIT" == "$3" ]]' \
    _ "$ROOT" "$TMP/legacyalias" "$(tail -n +1 "$CONF/deps/dependency.pin" | sed -n 's/^DEP_COMMIT=//p')"

if (( fail )); then
    echo "test-dependency-fetcher: FAILURES" >&2
    exit 1
fi
echo "test-dependency-fetcher: all checks passed"
