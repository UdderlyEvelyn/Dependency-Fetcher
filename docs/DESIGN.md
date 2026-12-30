# Design: one pin/fetch/update mechanism, three former copies

## What was extracted from where

| Prior implementation | Shape | Now |
|---|---|---|
| Free9x `tools/fetch-deps.sh` | Download pinned release zips by URL+SHA-256 into `.cache/deps`, verify, tmp+rename | Pattern source; Free9x itself not yet migrated (its deps are release *artifacts*, this tool's are *source trees/files* at commits — see MIGRATION) |
| DOSBox-Harness `tools/fetch-papers-please.sh` + `deps/papers-please.pin` | Single-file vendor pin: sibling `git show` or raw URL, SHA-256 verify, `--update-pin`, `--check-only` | `DEP_KIND=file` mode; consumer script is now a thin wrapper |
| CFlat `tools/fetch-dosbox-harness.sh` + `deps/dosbox-harness.pin` | Whole-tree vendor pin: `git archive`/tarball, tree hash, tarball hash, `--sync-head` (ancestor check, staged `make check`, flock), `--check-head` prompt, always-update env, `.gitignore` maintenance | `DEP_KIND=tree` mode; consumer script is now a thin wrapper |

## Manifest

Plain `KEY=VALUE` lines, parsed never executed
(`docs` examples in `consumer/dependency.pin.example`). Keys are
`DEP_`-prefixed; `DBH_`/`PP_` legacy prefixes normalize to `DEP_`
(and legacy `PP_SHA256` → `DEP_FILE_SHA256`), so existing pin files
keep parsing through a migration. The one semantic addition over
the CFlat original: `DEP_KIND=file` with `DEP_FILE`/`DEP_FILE_SHA256`
for single-file deps, and `DEP_GITIGNORE=0` for vendored copies that
are deliberately committed (DOSBox-Harness's Papers-Please file).

## Invariants

1. **Committed content only.** Local acquisition is
   `git archive <commit>` / `git show <commit>:<path>` — the
   source worktree's uncommitted changes can never be installed.
   Sync refuses non-descendant HEADs (history rewrites need a
   deliberate `--update-pin`).
2. **Verify before install, install atomically-ish.** Hashes are
   checked in a staging dir; swap keeps the old vendor until the
   new one is verified+validated. A failed fetch changes nothing.
3. **The pin is the record.** Manifest + fetch wrapper are
   committed in the consumer; the vendored tree normally is not
   (gitignored fetch output, maintained by the fetcher itself).
   `DEP_GITIGNORE=0` exists for the deliberate exception.
4. **Stable HEAD is the update channel.** Gate-entry `--sync-head`
   (flock, ancestor check, staged `DEP_VALIDATE_CMD`) is the only
   automatic mutation; per-attempt `--check-head` only prompts
   unless an always-update env (`DFETCH_ALWAYS_UPDATE=1` or the
   consumer-convention `DBH_HARNESS_ALWAYS_UPDATE=1`) upgrades it.
5. **Hashes are content, not timestamps** — same Papers-Please
   algorithm family (sorted paths → per-file sha256 → hash).

## Failure modes

- **Sibling repo absent, URL unreachable:** fetch/update fail
  loudly, existing vendor untouched. Standalone consumers with a
  committed vendor copy (`DEP_GITIGNORE=0`) or a populated vendor
  dir from an earlier fetch are unaffected.
- **Upstream history rewrite:** sync-head refuses (non-descendant);
  manual `--update-pin <commit>` is the deliberate override.
- **Validation command fails on staged tree:** nothing installed,
  manifest unchanged, log kept for triage. This is the mechanical
  enforcement of the stable-HEAD contract on the consumer side.
- **Tampered vendor tree:** `--check-only`/check-head-adjacent
  verification and the next fetch's tree hash catch it; refetch
  restores the pin.
- **Parallel gate entries:** flock on `$ROOT/build/.fetch-dep.lock`
  serializes mutating modes; read-only check-head never locks.
