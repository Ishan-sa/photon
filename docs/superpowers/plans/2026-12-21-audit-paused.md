# Paused 2026-12-21, about 15:35 (Ishan was updating Claude)

Plan and rules: `2026-12-21-audit-team.md`. Resume here.

**Done, on master:** GitHub hang fixed (Vision and Core ML run on `OwnThread`), caches keep what's in use when memory is
short (`WorkingSetCache`), CI watchdog (`scripts/ci-test.sh`), track C (data safety) merged. 1,414 tests passed on the
merge. The build installed in /Applications is from 12:08 and has none of this.

**Branches to finish (each has its own worktree in `.claude/worktrees/`):**
- `worktree-agent-adcd36344e704b1ad`, track A (Photos audit): fixes committed, master merged in and building. Left: run the
  tests on that merge, check the four files that had conflicts (LibraryModel, LRActions, DocumentFiles, Sidecar), and
  get the missing-features ranking.
- `worktree-agent-aafb54bf823600799`, track B (Compose audit): four fix commits. Left: `ComposeFuzzTests.swift` doesn't
  compile yet, then the random sequences, the PSD loss table, and merging master.
- `worktree-agent-a7a8a878672bcac1d`, track D (features): Color Lookup committed. Sky Replacement, Shadows/Highlights,
  Replace Color, Match Color and Equalize are unfinished.

**Not started:**
- `photon-cli export` / MCP `export` silently replace a same-named file in the destination if it has no sidecar (checked by
  hand: it replaced an unedited photo). Make `Exporter.run` pick a free name unless told to replace, add
  `existing = rename | replace | skip` to the tool, and have the app pass replace only after its own question.
- Command line and MCP gaps: Content-Aware Scale, Patch, Content-Aware Move/Extend, Select and Mask output. Do a full
  check of app commands against `Tools.all`.
- README "known gaps" is out of date (smart collections and large libraries are done).
- The CI comment and CONTRIBUTING say the tests overran because debug builds are slow; the real cause was the Vision hang.
- Then: the next Photos features from A's ranking, full tests, install, push, CI.

**GitHub minutes:** Mac runners on a private repo count 10x. Push once per milestone, not per merge.
