# Upgrades

One focused improvement per run. The backlog is ranked by user impact divided by risk.

## Backlog

1. **Correctness: Claude 1M families show a 1M window.** Claude Code now gives Opus 5.5, Fable and the other 1M families a 400,000-token working window and auto-compacts against it, so the bar reads low and drops at compaction. The fix is in review on `fix/claude-context-window` (PR #1). Merge it before starting more context work.
2. **Correctness: context shows a dash on very long Claude logs.** The reader scans at most the last 8 MiB and skips records over 1 MiB. Sessions with many large tool results and request blobs can have no usable assistant record in that tail. Read further back, or remember the last good reading for the file, when the tail has none.
3. **Readability: bar colors rarely warn before compaction.** The bar turns yellow at 85% and red at 95% of the window, but Claude Code auto-compacts at about 92% of its window. Consider thresholds based on the compaction point. This is a design decision, so ask first.
4. **Reliability: moved-session lookup lists every project folder.** When a Claude session's expected log is missing (for example, before its first write), `claudeContext` lists every folder under `~/.claude/projects` on each scan. Cache the miss for a few seconds or until the directory changes.
5. **Correctness: the window lookup depends on an undocumented setting.** After PR #1, the window comes from a cached Claude Code flag in `~/.claude.json`. If it disappears, the display quietly falls back to 1M. Add a test fixture for the fallback and a `warning` note when a known 1M family has no entry.
6. **Features: daily cost summary.** Add a menu item showing today's estimated cost across open sessions. It's local and read-only, built from the existing cost tallies.
7. **Developer experience: building replaces the installed app.** `./build.sh` writes into the checkout's `Agent Display.app`, so building another branch swaps the binary that `./restart.sh` launches. Document this, or add a build-only target.
8. **Features: launch at login.** This needs a login item (`SMAppService`), which is a permissions change, so it needs your approval before work starts.

## Done

### 2026-12-13 · Keep acronyms in session names

Session names re-cased every all-caps word, so a Claude session the user named with an acronym (for example "QA2") appeared as "Qa2", and folders like `SDK-kit` became "Sdk Kit". `shortLabel` now keeps an all-caps word that contains a digit or has at most three characters. Longer shouted words are still title-cased, so all-caps Codex thread titles (for example "ORBIT TRAIL") still read as "Orbit Trail". Lowercase words are capitalized and mixed-case words are left alone, as before.

- **Files:** `Agents.m`, `Tests.m`, `UPGRADES.md`
- **Verified:** A new check in the Claude registry test (chosen name, shouted name, folder acronym) failed before the change and passes after. `./test.sh` passes all 16 groups, and `./build.sh` has no warnings. In `./preview.sh` the acronym name now keeps its capitals while all-caps Codex titles stay title-cased. `./docs/screenshots.sh` output is byte-identical, so the example images didn't change. Labels don't touch USB or the live loop.
