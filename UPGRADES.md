# Upgrades

One focused improvement per run. The backlog is ranked by user impact divided by risk.

## Backlog

1. **Correctness: a briefly empty window table flips Claude cards to 1M.** On 2026-12-13, Claude Code emptied its cached per-model window table at 6:28 PM and refilled it at 6:41 PM. For those 13 minutes the panel showed 1,000,000 instead of 400,000. Keep the last full table through a short empty spell (for example an hour) before falling back to the model default, and add a test for the empty-table case.
2. **Reliability: the Codex tool count rereads the whole turn every scan.** `item_type` comes after the large `item_json` column and isn't indexed, and the database is reopened each scan, so a 10,000-item turn costs about 6% of a core. Cache the count per thread and turn, count only rows past the last seen `rollout_ordinal`, and recount when the row count or maximum ordinal goes down.
3. **Reliability: every frame is redrawn and re-encoded at 15 fps.** Drawing the board takes about 9% of a core and the JPEG encode about 8%. Skip the encode and USB send when the board image is unchanged, or slow down when only small animations change.
4. **Readability: bar colors rarely warn before compaction.** The bar turns yellow at 85% and red at 95% of the window, but Claude Code auto-compacts at about 92% of its window. Consider thresholds based on the compaction point. This is a design decision, so ask first.
5. **Reliability: moved-session lookup lists every project folder.** When a Claude session's expected log is missing (for example, before its first write), `claudeContext` lists every folder under `~/.claude/projects` on each scan. Cache the miss for a few seconds or until the directory changes.
6. **Features: daily cost summary.** Add a menu item showing today's estimated cost across open sessions. It's local and read-only, built from the existing cost tallies.
7. **Developer experience: building replaces the installed app.** `./build.sh` writes into the checkout's `Agent Display.app`, so building another branch swaps the binary that `./restart.sh` launches. Document this, or add a build-only target.
8. **Correctness: context could show a dash on very long Claude logs.** The reader scans at most the last 8 MiB and skips records over 1 MiB. A replay of more than 14,000 points across the four largest local logs (172 to 270 MB) found no case, so this ranks low until one is seen.
9. **Features: launch at login.** This needs a login item (`SMAppService`), which is a permissions change, so it needs your approval before work starts.

## Done

### 2026-12-13 · Rotate frames with a pixel copy

The app used 34 to 38% of a CPU core while agents were working. A 5-second sample showed the biggest single cost was the 90° rotation in `encodeFrame`, which drew each 1920 × 480 board through Core Graphics' general image path on every frame. Frames from `drawBoard` are now rotated with Accelerate's `vImageRotate90_ARGB8888`, a direct pixel copy. Any other image still takes the original drawing path. Rotation went from about 9 ms to about 1 ms per frame, which saves roughly 120 ms of CPU each second at 15 fps. The JPEG sent over USB is unchanged byte for byte. Accelerate is a system framework, so no dependency was added.

- **Files:** `Board.m`, `Tests.m`, `build.sh`, `test.sh`, `preview.sh`, `docs/screenshots.sh`, `UPGRADES.md`
- **Verified:** A new "Portrait frames" check renders 13 layouts (0 to 28 sessions, paging and animation frames) and requires each shipped JPEG to equal one made with the original rotation, byte for byte. It passed before and after the change, so it guards the payload rather than failing first, because the change is about speed. A side-by-side benchmark in one process measured 8.4 to 11.3 ms for the old rotation and 0.9 to 1.1 ms for the new one. `./test.sh` passes all 18 groups, `./build.sh` has no warnings, `./preview.sh` renders, and the example screenshots are byte-identical. With the panel connected, the relaunched app reached `Live` with no faults, a captured USB frame looked correct, and CPU measured 24 to 30% (the session mix differed from the earlier measurement).
- **Also logged:** PRs #1 (per-model Claude window) and #2 (acronyms in names) were merged.

### 2026-12-13 · Keep acronyms in session names

Session names re-cased every all-caps word, so a Claude session the user named with an acronym (for example "QA2") appeared as "Qa2", and folders like `SDK-kit` became "Sdk Kit". `shortLabel` now keeps an all-caps word that contains a digit or has at most three characters. Longer shouted words are still title-cased, so all-caps Codex thread titles (for example "ORBIT TRAIL") still read as "Orbit Trail". Lowercase words are capitalized and mixed-case words are left alone, as before.

- **Files:** `Agents.m`, `Tests.m`, `UPGRADES.md`
- **Verified:** A new check in the Claude registry test (chosen name, shouted name, folder acronym) failed before the change and passes after. `./test.sh` passes all 16 groups, and `./build.sh` has no warnings. In `./preview.sh` the acronym name now keeps its capitals while all-caps Codex titles stay title-cased. `./docs/screenshots.sh` output is byte-identical, so the example images didn't change. Labels don't touch USB or the live loop.
