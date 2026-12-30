# AGENTS.md — Dependency-Fetcher

Pinned, verified dependency installs (fetch → verify → install →
sync), generalized from Free9x's fetch-deps, DOSBox-Harness's
Papers-Please pin, and CFlat's DOSBox-Harness pin. Read `README.md`
(model + quick start) and `docs/DESIGN.md` (invariants) before
changing the lib.

## Standing rules

- **Verify before install, always.** Hashes (file/tree/tarball)
  are checked in staging; a failed fetch changes nothing — vendor
  tree and manifest untouched. Never add a path that installs
  unverified content.
- **Committed content only.** Local acquisition is
  `git archive`/`git show` at the pinned commit — never copy a
  worktree. Sync refuses non-descendant HEADs; deliberate
  `--update-pin` is the only override.
- **The pin is the committed record.** Manifests are plain
  KEY=VALUE, parsed never executed. Legacy `DBH_`/`PP_` key
  prefixes keep parsing (normalized to `DEP_`).
- **Gate-entry sync is the only automatic mutation** (flock,
  ancestor check, staged validation). Per-attempt checks prompt;
  always-update envs upgrade prompt to sync-or-refuse. Nothing
  mutates on a read-only path.
- **Keep machine-specific absolute paths out of docs** —
  placeholders (`<projects-dir>`, `/path/to/...`); layout
  assumptions behind env vars.

## Verify

```sh
make check   # bash -n + simulated-consumer test suite (tree/file/legacy/sync)
```

Shell only (bash). Commit locally only; `build/` is gitignored.
