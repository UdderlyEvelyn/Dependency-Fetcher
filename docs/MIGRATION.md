# Migration notes

Done (thin wrappers over `tools/fetch-dep.sh`, interfaces preserved):

- **DOSBox-Harness** (`tools/fetch-papers-please.sh`):
  `deps/papers-please.pin` migrated `PP_*` → `DEP_*` keys with
  `DEP_KIND=file`, `DEP_GITIGNORE=0` (vendored copy stays
  committed). `--check-only`, `--dest`, `--update-pin` interface
  unchanged for callers/Makefile.
- **CFlat** (`tools/fetch-dosbox-harness.sh`):
  `deps/dosbox-harness.pin` migrated `DBH_*` → `DEP_*` keys with
  `DEP_KIND=tree`, `DEP_HASH_PATHS=lib tools`,
  `DEP_VALIDATE_CMD=make check`. Flags (`--check-only`,
  `--sync-head`, `--check-head`, `--update-pin [COMMIT]`,
  always-update env) unchanged; `test.sh`/`test-guest.sh`/
  `test-dosbox.sh` call sites untouched.

Not yet migrated (intentionally):

- **Free9x `tools/fetch-deps.sh`** downloads upstream *release
  artifacts* (zips with their own install layout into `.cache`),
  not source trees at commits. The pin/verify/cache discipline is
  the same, but the install step differs; migrating it would mean
  a `DEP_KIND=artifact` mode. Left as a future candidate so this
  extraction stays scoped to the vendoring-into-consumers pattern
  it was extracted from.
- **DOSBox-Harness's own `lib/vendor/papers-please.sh`** remains
  committed (single file, `DEP_GITIGNORE=0`) by design: harness
  clones work offline with the loaded library, with the embedded
  fingerprint fallback behind it.

Wrapper location convention: consumers resolve Dependency-Fetcher
at `$DFETCH_ROOT`, else `../Dependency-Fetcher` beside the consumer
root (the workspace sibling layout). Standalone consumers can
vendor `lib/dependency-fetcher.sh` + `tools/fetch-dep.sh` together
and point their wrapper at the vendored copy instead.
