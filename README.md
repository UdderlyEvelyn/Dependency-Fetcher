# Dependency-Fetcher

Pinned, verified dependency installs for shell-based projects:
declare a dependency by commit + content hashes in a plain manifest,
fetch exactly that revision (local git repo or published URL),
verify it, install it as a vendored tree or single file — and keep
it current through a stable-HEAD sync trigger instead of tracking a
live sibling checkout.

Extracted from three implementations of the same pattern in this
workspace: Free9x's `fetch-deps.sh` (pinned curl downloads),
DOSBox-Harness's Papers-Please pin (single-file vendor), and CFlat's
DOSBox-Harness pin (whole-tree vendor with sync-head). Those
consumers now delegate here through thin wrappers.

## The model

```
deps/<name>.pin ──► fetch-dep.sh ──► vendor/<name>/ (gitignored)
   commit+hashes     acquire+verify     installed only if verified
```

- **Pin manifest** (`KEY=VALUE`, never executed): `DEP_COMMIT`,
  tree/file/tarball SHA-256s, source repo or `%COMMIT%` URL
  template, dest, hash paths, optional validation command.
  Legacy `DBH_`/`PP_` prefixes are accepted and normalized.
- **Acquire**: `git archive <commit>` from a local repo (no
  network, committed content only — worktree WIP can never leak
  in), else curl the published archive/raw file.
- **Verify**: per-file SHA-256 (file mode), tree content hash
  (path-sorted sha256sum of sha256sums, the Papers-Please
  algorithm), optional tarball hash. Any mismatch installs nothing.
- **Install**: staging dir + swap (previous vendor restored on
  failure), flock-serialized, `.gitignore` maintained for the dest.
- **Update**: `--update-pin [COMMIT]` (default source HEAD) fetches,
  optionally runs `DEP_VALIDATE_CMD` (e.g. `make check`) in the
  staged tree, rewrites the manifest. Rollback = pin an old commit.
- **Sync trigger**: `--sync-head` advances the pin to committed
  HEAD when it is a descendant of the pin (refuses rewrites),
  validating before install. Gate entries call it once;
  `--check-head` on every attempt prompts when HEAD is newer, and
  `DFETCH_ALWAYS_UPDATE=1` (alias `DBH_HARNESS_ALWAYS_UPDATE=1`)
  upgrades the prompt to a real sync-or-refuse.
- **Stable-HEAD contract**: sync is only safe because upstream
  `main` is always green — maintainers commit only after tests
  pass; the staged validation is the mechanical backstop.

## Quick start

```sh
# as a library:
source /path/to/Dependency-Fetcher/lib/dependency-fetcher.sh
dfetch_fetch deps/dependency.pin "$PWD"

# as a CLI (consumers usually wrap this, see consumer/):
tools/fetch-dep.sh --manifest deps/dependency.pin --root "$PWD" fetch
tools/fetch-dep.sh --manifest deps/dependency.pin --root "$PWD" check
tools/fetch-dep.sh --manifest deps/dependency.pin --root "$PWD" sync-head
tools/fetch-dep.sh --manifest deps/dependency.pin --root "$PWD" check-head
```

Adopting in a project: copy `consumer/fetch-dependency.sh` to your
`tools/` and `consumer/dependency.pin.example` to `deps/`, run
`--update-pin` once, add the runner hook from `consumer/README.md`.
Worked consumers: **CFlat** (DOSBox-Harness whole-tree vendor) and
**DOSBox-Harness** (Papers-Please single-file vendor).

## Layout

| Path | What |
|---|---|
| `lib/dependency-fetcher.sh` | Core: pin parsing, acquire/verify/install, update/sync/check-head, gitignore maintenance. |
| `tools/fetch-dep.sh` | Generic CLI (`fetch|check|update-pin|sync-head|check-head`). |
| `consumer/` | Copy-me wrapper template, pin example, adoption README + runner hook. |
| `tests/test-dependency-fetcher.sh` | Simulated upstream/consumer tests (tree + file modes, tamper refusal, sync/always-update, legacy key aliases). |
| `docs/DESIGN.md` | How the three prior implementations map here; invariants and failure modes. |
| `docs/MIGRATION.md` | Consumer migration notes (CFlat/DOSBox-Harness wrappers done; Free9x fetch-deps as future candidate). |

`make check` runs the test suite; `make demo`… (no demo — the tests are the walkthrough: simulated upstream → pin → fetch → tamper → sync → rollback).
