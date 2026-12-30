#!/usr/bin/env bash
# Dependency-Fetcher core library: pinned, verified dependency installs.
#
# Generalized from three prior implementations of the same pattern:
#   * Free9x tools/fetch-deps.sh (pinned curl downloads + SHA-256 cache)
#   * DOSBox-Harness tools/fetch-papers-please.sh (single-file vendor pin)
#   * CFlat tools/fetch-dosbox-harness.sh (whole-tree vendor pin with
#     sync-head/check-head/always-update consumer triggers)
#
# A consumer declares one dependency in a plain KEY=VALUE pin manifest
# (see consumer/dependency.pin.example).  This library fetches the
# pinned commit -- from a local git repo (`git archive`/`git show`,
# no network) or a published URL (curl) -- verifies content hashes
# (per-file SHA-256, tree hash, optional tarball hash), installs by
# staging-dir swap, and maintains the consumer .gitignore for the
# vendor dest.  Modes: fetch, check, update-pin, sync-head,
# check-head (with DBH_HARNESS_ALWAYS_UPDATE-style upgrade via
# DFETCH_ALWAYS_UPDATE=1 / DBH_HARNESS_ALWAYS_UPDATE=1).
#
# Manifest keys (DEP_ prefix; legacy DBH_/PP_ prefixes accepted):
#   DEP_NAME            label for messages (default: dependency)
#   DEP_KIND            tree (default) | file
#   DEP_COMMIT          pinned commit
#   DEP_TREE_SHA256     tree mode: content hash of DEP_HASH_PATHS
#   DEP_FILE_SHA256     file mode: hash of the single fetched file
#                       (legacy PP_SHA256 maps here)
#   DEP_TARBALL_SHA256  optional: hash of the published archive
#   DEP_SOURCE_REPO     git repo (relative to consumer root or absolute)
#   DEP_URL             %COMMIT% template (raw file or archive URL)
#   DEP_DEST            install destination (relative to consumer root)
#   DEP_FILE            file mode: path of the file in the repo
#   DEP_HASH_PATHS      tree mode: space-separated dirs to hash
#                       (default ".", marker file excluded)
#   DEP_VALIDATE_CMD    optional command run in the staged tree
#                       before an update-pin/sync install
#   DEP_GITIGNORE       1 (default) maintain .gitignore for dest;
#                       0 when the vendored copy is committed on purpose
#
# This file only defines functions; sourcing it fetches nothing.

# --- pin manifest parsing ---------------------------------------------------

DEP_NAME="dependency"
DEP_KIND="tree"
DEP_COMMIT=""
DEP_TREE_SHA256=""
DEP_TARBALL_SHA256=""
DEP_FILE_SHA256=""
DEP_SOURCE_REPO=""
DEP_FILE=""
DEP_URL=""
DEP_DEST=""
DEP_HASH_PATHS="."
DEP_VALIDATE_CMD=""
DEP_GITIGNORE=1
_DF_SOURCE_REPO_RAW=""

dfetch_parse_pin() {
    local manifest="$1"
    DEP_NAME="dependency"; DEP_KIND="tree"; DEP_COMMIT=""
    DEP_TREE_SHA256=""; DEP_TARBALL_SHA256=""; DEP_FILE_SHA256=""
    DEP_SOURCE_REPO=""; DEP_FILE=""; DEP_URL=""; DEP_DEST=""
    DEP_HASH_PATHS="."; DEP_VALIDATE_CMD=""; DEP_GITIGNORE=1
    local key value norm
    while IFS='=' read -r key value; do
        case "$key" in
            '#'*) continue ;;
            "") continue ;;
        esac
        # Legacy DBH_/PP_ prefixes normalize to DEP_.
        norm="$key"
        case "$norm" in
            DBH_*) norm="DEP_${norm#DBH_}" ;;
            PP_*)  norm="DEP_${norm#PP_}" ;;
        esac
        [[ "$norm" == "DEP_SHA256" ]] && norm="DEP_FILE_SHA256"
        case "$norm" in
            DEP_NAME|DEP_KIND|DEP_COMMIT|DEP_TREE_SHA256|DEP_TARBALL_SHA256|\
            DEP_FILE_SHA256|DEP_SOURCE_REPO|DEP_FILE|DEP_URL|DEP_DEST|\
            DEP_HASH_PATHS|DEP_VALIDATE_CMD|DEP_GITIGNORE)
                printf -v "$norm" '%s' "$value" ;;
            *)
                echo "dfetch: ignoring unknown pin key: $key" >&2 ;;
        esac
    done < "$manifest"
    _DF_SOURCE_REPO_RAW="$DEP_SOURCE_REPO"
    [[ -n "$DEP_COMMIT" ]] || {
        echo "dfetch: incomplete pin manifest (no DEP_COMMIT): $manifest" >&2
        return 1
    }
    if [[ "$DEP_KIND" == "file" ]]; then
        [[ -n "$DEP_FILE_SHA256" && -n "$DEP_FILE" && -n "$DEP_DEST" ]] || {
            echo "dfetch: file-mode manifest needs DEP_FILE_SHA256/DEP_FILE/DEP_DEST" >&2
            return 1
        }
    else
        [[ -n "$DEP_TREE_SHA256" && -n "$DEP_DEST" ]] || {
            echo "dfetch: tree-mode manifest needs DEP_TREE_SHA256/DEP_DEST" >&2
            return 1
        }
    fi
    return 0
}

# Resolve source repo (manifest value, $DFETCH_SOURCE_REPO override)
# and dest (override arg or manifest) against the consumer root.
_dfetch_resolve() {
    local root="$1"
    local dest_override="${2:-}"
    _DF_ROOT="$root"
    _DF_SOURCE_REPO="${DFETCH_SOURCE_REPO:-$DEP_SOURCE_REPO}"
    [[ "$_DF_SOURCE_REPO" == /* ]] || _DF_SOURCE_REPO="$root/$_DF_SOURCE_REPO"
    _DF_DEST="${dest_override:-$DEP_DEST}"
    [[ "$_DF_DEST" == /* ]] || _DF_DEST="$root/$_DF_DEST"
}

_dfetch_sha256() { sha256sum "$1" | cut -d' ' -f1; }

# Tree hash over DEP_HASH_PATHS inside a staged/installed tree.
# Same algorithm as Papers-Please/harness fingerprinting: sorted
# null-separated paths, per-file sha256sum lines, hash the lot.
_dfetch_tree_hash() {
    local dir="$1"
    local -a paths=()
    # Word-split is intended: DEP_HASH_PATHS is a space list.
    # shellcheck disable=SC2206
    paths=($DEP_HASH_PATHS)
    (cd "$dir" && find "${paths[@]}" -type f ! -name '.pin-commit' -print0 \
        | LC_ALL=C sort -z | xargs -0 -r sha256sum | sha256sum | cut -d' ' -f1)
}

# Acquire COMMIT payload into STAGE (a directory).  Tree mode fills
# STAGE with the tree; file mode puts the single file at
# STAGE/<basename DEP_DEST>.  Sets _DF_TARBALL_FILE when a tarball
# was downloaded (for optional tarball-hash recording on update).
_dfetch_acquire() {
    local commit="$1" stage="$2"
    _DF_TARBALL_FILE=""
    if [[ -d "$_DF_SOURCE_REPO/.git" ]] \
       && git -C "$_DF_SOURCE_REPO" cat-file -e "$commit^{commit}" 2>/dev/null; then
        if [[ "$DEP_KIND" == "file" ]]; then
            git -C "$_DF_SOURCE_REPO" show "$commit:$DEP_FILE" > "$stage/$(basename "$DEP_DEST")" || return 1
        else
            git -C "$_DF_SOURCE_REPO" archive "$commit" | tar -x -C "$stage" || return 1
        fi
        return 0
    fi
    if [[ -n "$DEP_URL" ]]; then
        local url="${DEP_URL//%COMMIT%/$commit}"
        if [[ "$DEP_KIND" == "file" ]]; then
            curl -fsSL --retry 3 --connect-timeout 15 \
                -o "$stage/$(basename "$DEP_DEST")" "$url" || return 1
        else
            _DF_TARBALL_FILE="$stage.tar.gz"
            curl -fsSL --retry 3 --connect-timeout 15 \
                -o "$_DF_TARBALL_FILE" "$url" || return 1
            local xdir="$stage.x"
            mkdir -p "$xdir"
            tar -xzf "$_DF_TARBALL_FILE" -C "$xdir" --strip-components=1 || return 1
            cp -a "$xdir"/. "$stage"/
            rm -rf -- "$xdir"
        fi
        return 0
    fi
    return 1
}

_dfetch_verify_tarball() {
    [[ -n "$_DF_TARBALL_FILE" && -n "$DEP_TARBALL_SHA256" ]] || return 0
    [[ "$(_dfetch_sha256 "$_DF_TARBALL_FILE")" == "$DEP_TARBALL_SHA256" ]]
}

# Run DEP_VALIDATE_CMD in the staged tree (update/sync installs only).
# The staged tree is not at the source repo's location, so sibling
# resolutions inside it (e.g. a wrapper looking for
# ../Dependency-Fetcher) would miss: pass DFETCH_ROOT derived from
# the source repo's sibling when the caller did not set it.
_dfetch_validate() {
    local stage="$1"
    [[ -n "$DEP_VALIDATE_CMD" ]] || return 0
    local log=""
    log="$(mktemp "${TMPDIR:-/tmp}/dfetch-validate.XXXXXX.log")"
    echo "dfetch: validating staged $DEP_NAME ($DEP_VALIDATE_CMD)..."
    local df_root="${DFETCH_ROOT:-}"
    if [[ -z "$df_root" && -d "$_DF_SOURCE_REPO/../Dependency-Fetcher" ]]; then
        df_root="$(cd "$_DF_SOURCE_REPO/../Dependency-Fetcher" && pwd)"
    fi
    if ! (cd "$stage" && DFETCH_ROOT="$df_root" bash -c "$DEP_VALIDATE_CMD") > "$log" 2>&1; then
        echo "dfetch: staged $DEP_NAME FAILED validation; refusing to install (log: $log)" >&2
        tail -30 "$log" >&2
        return 1
    fi
    echo "dfetch: staged $DEP_NAME validation passed (log: $log)"
    return 0
}

# Swap STAGE (dir for tree mode, file for file mode is handled by
# caller moving it) into place.  Tree mode only; file mode caller
# installs the staged file directly.
_dfetch_swap_tree() {
    local stage="$1" dest="$_DF_DEST" old="$_DF_DEST.old.$$"
    printf '%s\n' "$DEP_COMMIT" > "$stage/.pin-commit"
    mkdir -p "$(dirname "$dest")"
    if [[ -e "$dest" ]]; then mv -f "$dest" "$old"; fi
    if ! mv -f "$stage" "$dest"; then
        [[ -e "$old" ]] && mv -f "$old" "$dest"
        echo "dfetch: install failed, previous $DEP_NAME restored" >&2
        return 1
    fi
    rm -rf -- "$old"
    return 0
}

_dfetch_maintain_gitignore() {
    [[ "$DEP_GITIGNORE" == "1" ]] || return 0
    case "$_DF_DEST" in
        "$_DF_ROOT"/*)
            local pat="/${_DF_DEST#$_DF_ROOT/}"
            [[ "$DEP_KIND" == "tree" ]] && pat="${pat%/}/"
            if ! grep -qxF -- "$pat" "$_DF_ROOT/.gitignore" 2>/dev/null; then
                printf '%s\n' "$pat" >> "$_DF_ROOT/.gitignore"
                echo "dfetch: added $pat to .gitignore (vendored $DEP_NAME is fetch output, not committed)"
            fi
            ;;
    esac
}

_dfetch_rewrite_manifest() {
    local manifest="$1" commit="$2" tree_sha="$3" file_sha="$4" tarball_sha="$5"
    {
        echo "# Pinned $DEP_NAME dependency (Dependency-Fetcher; see consumer/)."
        echo "# Bump deliberately: fetch-dep.sh ... update-pin [COMMIT]"
        echo "# then run the consumer gates and commit manifest + vendored tree together"
        echo "# (or keep the tree gitignored when DEP_GITIGNORE=1)."
        echo "DEP_NAME=$DEP_NAME"
        echo "DEP_KIND=$DEP_KIND"
        echo "DEP_COMMIT=$commit"
        [[ -n "$tree_sha" ]] && echo "DEP_TREE_SHA256=$tree_sha"
        [[ -n "$file_sha" ]] && echo "DEP_FILE_SHA256=$file_sha"
        echo "DEP_TARBALL_SHA256=$tarball_sha"
        echo "DEP_SOURCE_REPO=$_DF_SOURCE_REPO_RAW"
        [[ -n "$DEP_FILE" ]] && echo "DEP_FILE=$DEP_FILE"
        echo "DEP_URL=$DEP_URL"
        echo "DEP_DEST=$DEP_DEST"
        echo "DEP_HASH_PATHS=$DEP_HASH_PATHS"
        [[ -n "$DEP_VALIDATE_CMD" ]] && echo "DEP_VALIDATE_CMD=$DEP_VALIDATE_CMD"
        echo "DEP_GITIGNORE=$DEP_GITIGNORE"
    } > "$manifest.tmp.$$"
    mv -f "$manifest.tmp.$$" "$manifest"
}

# --- public operations -------------------------------------------------------
# All take MANIFEST ROOT [DEST_OVERRIDE].  Mutating operations
# assume the caller serialized access (CLI flock).

dfetch_fetch() {
    local manifest="$1" root="$2" dest_override="${3:-}"
    dfetch_parse_pin "$manifest" || return 1
    _dfetch_resolve "$root" "$dest_override"
    mkdir -p "$(dirname "$_DF_DEST")"
    local stage="$_DF_DEST.tmp.$$"
    (
    trap 'rm -rf -- "$stage"' EXIT
    rm -rf -- "$stage"; mkdir -p "$stage"
    _dfetch_acquire "$DEP_COMMIT" "$stage" || {
        echo "dfetch: could not acquire $DEP_NAME at $DEP_COMMIT (source $_DF_SOURCE_REPO, url $DEP_URL)" >&2
        return 1
    }
    _dfetch_verify_tarball || {
        echo "dfetch: tarball sha256 mismatch for $DEP_NAME; refusing to install" >&2
        return 1
    }
    if [[ "$DEP_KIND" == "file" ]]; then
        local f="$stage/$(basename "$DEP_DEST")"
        [[ "$(_dfetch_sha256 "$f")" == "$DEP_FILE_SHA256" ]] || {
            echo "dfetch: file sha256 mismatch for $DEP_NAME; refusing to install" >&2
            return 1
        }
        mkdir -p "$(dirname "$_DF_DEST")"
        mv -f "$f" "$_DF_DEST" || return 1
        echo "dfetch: fetched $DEP_NAME file -> $_DF_DEST (pin $DEP_COMMIT)"
    else
        local actual=""
        actual="$(_dfetch_tree_hash "$stage")" || return 1
        [[ "$actual" == "$DEP_TREE_SHA256" ]] || {
            echo "dfetch: tree hash mismatch for $DEP_NAME: have $actual want $DEP_TREE_SHA256; refusing" >&2
            return 1
        }
        _dfetch_swap_tree "$stage" || return 1
        echo "dfetch: fetched $DEP_NAME tree -> $_DF_DEST (pin $DEP_COMMIT, tree=$actual)"
    fi
    _dfetch_maintain_gitignore
    )
}

dfetch_check() {
    local manifest="$1" root="$2" dest_override="${3:-}"
    dfetch_parse_pin "$manifest" || return 1
    _dfetch_resolve "$root" "$dest_override"
    if [[ "$DEP_KIND" == "file" ]]; then
        [[ -f "$_DF_DEST" ]] || { echo "dfetch: no vendored $DEP_NAME at $_DF_DEST (run fetch)" >&2; return 1; }
        if [[ "$(_dfetch_sha256 "$_DF_DEST")" == "$DEP_FILE_SHA256" ]]; then
            echo "vendored $DEP_NAME OK: sha256=$DEP_FILE_SHA256 (pin $DEP_COMMIT)"
            return 0
        fi
        echo "dfetch: vendored $DEP_NAME file hash mismatch" >&2
        return 1
    fi
    [[ -d "$_DF_DEST/lib" || -d "$_DF_DEST" ]] || {
        echo "dfetch: no vendored $DEP_NAME at $_DF_DEST (run fetch)" >&2; return 1; }
    local actual=""
    actual="$(_dfetch_tree_hash "$_DF_DEST")" || return 1
    local marker=""
    marker="$(cat "$_DF_DEST/.pin-commit" 2>/dev/null || echo none)"
    if [[ "$actual" == "$DEP_TREE_SHA256" && "$marker" == "$DEP_COMMIT" ]]; then
        echo "vendored $DEP_NAME OK: tree=$actual pin=$DEP_COMMIT"
        return 0
    fi
    echo "dfetch: vendored $DEP_NAME mismatch (tree have $actual want $DEP_TREE_SHA256; marker have $marker want $DEP_COMMIT)" >&2
    return 1
}

dfetch_update_pin() {
    local manifest="$1" root="$2" commit_arg="${3:-}"
    dfetch_parse_pin "$manifest" || return 1
    _dfetch_resolve "$root"
    local commit=""
    [[ -d "$_DF_SOURCE_REPO/.git" ]] || {
        echo "dfetch: update-pin needs the source repo at $_DF_SOURCE_REPO" >&2; return 1; }
    if [[ -n "$commit_arg" ]]; then
        commit="$(git -C "$_DF_SOURCE_REPO" rev-parse "$commit_arg^{commit}")" || return 1
    else
        commit="$(git -C "$_DF_SOURCE_REPO" rev-parse HEAD)" || return 1
    fi
    mkdir -p "$(dirname "$_DF_DEST")"
    local stage="$_DF_DEST.tmp.$$"
    (
    trap 'rm -rf -- "$stage"' EXIT
    rm -rf -- "$stage"; mkdir -p "$stage"
    _dfetch_acquire "$commit" "$stage" || {
        echo "dfetch: could not acquire $DEP_NAME at $commit" >&2; return 1; }
    _dfetch_validate "$stage" || return 1
    local tree_sha="" file_sha="" tarball_sha=""
    if [[ "$DEP_KIND" == "file" ]]; then
        file_sha="$(_dfetch_sha256 "$stage/$(basename "$DEP_DEST")")"
    else
        tree_sha="$(_dfetch_tree_hash "$stage")" || return 1
    fi
    if [[ -n "$_DF_TARBALL_FILE" && -f "$_DF_TARBALL_FILE" ]]; then
        tarball_sha="$(_dfetch_sha256 "$_DF_TARBALL_FILE")"
    fi
    # Install first (swap for tree, move for file), then rewrite pin.
    if [[ "$DEP_KIND" == "file" ]]; then
        mv -f "$stage/$(basename "$DEP_DEST")" "$_DF_DEST" || return 1
    else
        DEP_COMMIT="$commit"
        _dfetch_swap_tree "$stage" || return 1
    fi
    _dfetch_maintain_gitignore
    _dfetch_rewrite_manifest "$manifest" "$commit" "$tree_sha" "$file_sha" "$tarball_sha"
    echo "pin updated: $DEP_NAME commit=$commit tree=${tree_sha:-<file>} file=${file_sha:-<tree>} tarball=${tarball_sha:-<none>}"
    )
}

dfetch_sync_head() {
    local manifest="$1" root="$2"
    dfetch_parse_pin "$manifest" || return 1
    _dfetch_resolve "$root"
    if [[ ! -d "$_DF_SOURCE_REPO/.git" ]]; then
        echo "dfetch: sync-head: no source repo at $_DF_SOURCE_REPO; keeping pin $DEP_COMMIT"
        return 0
    fi
    local head=""
    head="$(git -C "$_DF_SOURCE_REPO" rev-parse HEAD)" || return 1
    if [[ "$head" == "$DEP_COMMIT" ]]; then
        if dfetch_check "$manifest" "$root" >/dev/null 2>&1; then
            echo "dfetch: sync-head: already at HEAD $DEP_COMMIT"
            return 0
        fi
        echo "dfetch: sync-head: vendored copy behind/corrupt at same HEAD; refetching pin"
        dfetch_fetch "$manifest" "$root"
        return $?
    fi
    if ! git -C "$_DF_SOURCE_REPO" merge-base --is-ancestor "$DEP_COMMIT" "$head" 2>/dev/null; then
        echo "dfetch: sync-head: refusing non-descendant HEAD $head (pin $DEP_COMMIT not an ancestor; history rewrite?) -- use update-pin deliberately" >&2
        return 1
    fi
    if [[ -n "$(git -C "$_DF_SOURCE_REPO" status --porcelain 2>/dev/null | head -1)" ]]; then
        echo "dfetch: sync-head: source worktree has uncommitted changes; syncing committed HEAD only (WIP ignored)"
    fi
    echo "dfetch: sync-head: advancing pin $DEP_COMMIT -> $head"
    dfetch_update_pin "$manifest" "$root" "$head"
}

# Read-only HEAD check (or sync when always-update is set).
# Returns 0 silent at HEAD, 3 newer-available, 4 non-descendant.
dfetch_check_head() {
    local manifest="$1" root="$2"
    if [[ "${DFETCH_ALWAYS_UPDATE:-}" == "1" || "${DBH_HARNESS_ALWAYS_UPDATE:-}" == "1" ]]; then
        echo "dfetch: always-update set: syncing instead of prompting"
        dfetch_sync_head "$manifest" "$root"
        return $?
    fi
    dfetch_parse_pin "$manifest" || return 1
    _dfetch_resolve "$root"
    [[ -d "$_DF_SOURCE_REPO/.git" ]] || return 0
    local head=""
    head="$(git -C "$_DF_SOURCE_REPO" rev-parse HEAD 2>/dev/null || true)"
    [[ -n "$head" && "$head" != "$DEP_COMMIT" ]] || return 0
    local short_head="${head:0:12}" short_pin="${DEP_COMMIT:0:12}"
    if git -C "$_DF_SOURCE_REPO" merge-base --is-ancestor "$DEP_COMMIT" "$head" 2>/dev/null; then
        local dirty=""
        [[ -n "$(git -C "$_DF_SOURCE_REPO" status --porcelain 2>/dev/null | head -1)" ]] \
            && dirty=" (source worktree has uncommitted changes; sync uses committed HEAD only)"
        echo "dfetch: notice: $DEP_NAME stable HEAD $short_head is newer than vendored pin $short_pin$dirty" >&2
        echo "dfetch: run fetch-dep.sh --sync-head to update (continuing with the pin)" >&2
        return 3
    fi
    echo "dfetch: notice: $DEP_NAME HEAD $short_head is NOT a descendant of vendored pin $short_pin (history rewrite?); run update-pin deliberately (continuing with the pin)" >&2
    return 4
}
