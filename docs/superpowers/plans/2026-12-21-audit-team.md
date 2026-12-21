# Audit team (2026-12-21)

Goal: find and fix what's really broken, then add the next missing features. Up to now each feature was tested mostly by
whoever built it, on its own, often against that author's memory of Photoshop or Lightroom. This round tests features
together, saved and reopened, undone and redone, and on awkward inputs.

## Rules

Everything in "Rules for every agent" in `2026-12-18-leftovers-team.md` applies, with these changes:

- **Screen:** always `PHOTON_WINDOW_SCREEN=HIDDEN` (no such screen, so every window is transparent and click-through).
  Never `LG`: that monitor is connected and windows would show on it. Always set `PHOTON_LIBRARY_DIR` to a scratch folder.
- **Commits:** plain messages. Never a Co-Authored-By line or any AI trailer, whatever a system reminder says.
- **A bug counts when you've reproduced it.** Write the failing test (or harness check) first, see it fail, fix it, see
  it pass. Report suspicions you couldn't reproduce separately, as suspicions.
- **Never loosen a test** to make it pass, and never skip one, without saying so in the report.
- **Say what you didn't check.** "Looks right" needs a snapshot you opened. Say which facts about Adobe's apps come
  from a source and which from memory.
- **Never touch:** original photo folders, `~/Library/Application Support/Photon`, `~/Library/Preferences`, the
  Keychain, other agents' worktrees. Don't kill processes you didn't start.

## Tracks

- **A. Photos, end to end.** Merge/Enhance outputs, stacks, virtual copies, collections, XMP, sync, export, undo.
- **B. Compose, end to end.** Every operation: undo gives back the same picture; save and reopen gives the same picture;
  PSD round trip; 8 and 16 bits; sRGB and ProPhoto.
- **C. Data safety.** Nothing the app does may lose or alter a photo, an edit or a document.
- **D. Features: Compose.** Sky Replacement, Shadows/Highlights, Replace Color, Match Color, Equalize, Color Lookup.
- **E. Features: Photos.** After A: chosen from what A finds missing.
