# Consumer template: pinned-vendor/fetch integration

For projects that vendor a dependency (whole tree or single file)
at a pinned commit instead of tracking a live sibling checkout:

1. Copy `fetch-dependency.sh` to your `tools/` (as
   `fetch-<your-dep>.sh`) and `dependency.pin.example` to
   `deps/dependency.pin`; adjust source repo / URL / dest.
2. Run `./tools/fetch-<your-dep>.sh --update-pin` once to fill in
   the real hashes from the source HEAD, then commit the manifest.
3. The fetch maintains your `.gitignore` for the vendor dest
   (`DEP_GITIGNORE=1`): the tree is fetch output, the pin is the
   committed record. Set `DEP_GITIGNORE=0` only when the vendored
   copy is deliberately committed (single-file deps).
4. Paste the runner hook (below) into your test/runner entry point
   so first use installs the pin automatically and every attempt
   checks for a newer stable HEAD.

Worked consumers: CFlat (`tools/fetch-dosbox-harness.sh` →
DOSBox-Harness tree) and DOSBox-Harness itself
(`tools/fetch-papers-please.sh` → single-file Papers-Please lib).

```sh
# Runner hook (adapt paths/names):
if [[ ! -f "$VENDOR/lib/dosbox-harness.sh" && -z "${DFETCH_ROOT:-}" ]]; then
    echo "runner: vendored dependency missing; installing pin"
    "$ROOT/tools/fetch-<your-dep>.sh" || exit 1
fi
if [[ "${DFETCH_ALWAYS_UPDATE:-}${DBH_HARNESS_ALWAYS_UPDATE:-}" == "1" ]]; then
    "$ROOT/tools/fetch-<your-dep>.sh" --check-head || {
        echo "runner: always-update sync failed; refusing stale pin" >&2; exit 1; }
else
    "$ROOT/tools/fetch-<your-dep>.sh" --check-head || true
fi
```

Update flow afterwards: gate entries run `--sync-head` (advance
to stable committed HEAD when descendant, validated by the staged
tree's `DEP_VALIDATE_CMD`); everyone else gets prompted by
`--check-head` on each attempt. Manual bumps: `--update-pin
[COMMIT]`; rollback is `--update-pin <old-commit>`.
