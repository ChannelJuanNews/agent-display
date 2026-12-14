# Upgrades

One focused improvement per run. The backlog is ranked by user impact divided by risk.

## Backlog

1. **Features: launch at login.** This needs a login item (`SMAppService`), which is a permissions change, so it needs your approval before work starts.

## Done

### 2026-12-14 · Recover context readings in long Claude sessions

A synthetic 9 MiB tool result hid a valid token reading on the previous build. A large assistant record could also leave the display on an older count. The context reader now scans backward in fixed blocks, going beyond the usual 8 MiB only when Claude usage is missing. It reduces large record payloads before decoding metadata. Compactions supersede older usage. The tool counter retains its 8 MiB limit and marks incomplete counts.

A prior deep reading can be reused after an append when the file identity, boundary samples and record separator match. A partial line that gains its closing bytes forces another read. This uses memory only and shares the existing log fingerprint helper with the cost reader.

The new tests cover distant readings, large strings, arrays, metadata after content, compaction, escaped quotes at block boundaries, interrupted appends, foreign sessions, rewrites and replacement. The core suite passed AddressSanitizer and UndefinedBehaviorSanitizer. All 160 sampled points from four local Claude logs matched the earlier reader for usage, limits, tool counts and partial flags. The reference PNGs were unchanged.

On a synthetic log with a 128 MiB result, five uncached reads took 26 to 282 ms. The median was 27 ms. Across 65 small appends, the median was 0.55 ms. Those figures measure context lookup only.

Local `main` advanced to the PR #16 merge and the merged branch was removed locally and on GitHub.

### 2026-12-13 · Resume token-cost calculations on restart

The app saves a bounded, owner-only checkpoint of open-session cost data. After a restart it checks file identities, timestamps, sizes and boundary samples, then parses newly appended records. A bad checkpoint or changed log triggers a fresh calculation. Pricing and time zone changes invalidate old totals. Closed sessions still leave the daily total. Offline tools read the logs independently.

In seven local trials, each cached process ran between two full scans on the same Mac. With three priced sessions and about 308 MB of logs, median first roster scan time fell from 537 ms to 27 ms. All 21 session readings matched an adjacent full scan, including daily and lifetime amounts, child costs and request counts. These timings cover the first scan, excluding app launch and USB initialization. The first uncached run still reads the history.

All 30 local checks passed. The tests cover duplicate and revised replies, worker attribution, model changes, split writes, replacement, truncation, damaged caches, privacy, permissions, time zones and closing sessions. Core tests passed AddressSanitizer and UndefinedBehaviorSanitizer. The build-only target and preview passed and the reference PNGs were byte-identical.

Local `main` advanced to the PR #15 merge and the merged branch was deleted locally and on GitHub.

### 2026-12-13 · Follow moved Claude session logs

A resumed Claude session could trigger a search through every project folder once per second. Renaming its log could also leave the cost reader using the old location because the file identity, size and modification time survived the move.

The display now checks the expected path first, then a remembered folder for this project root and session ID. It verifies each candidate before use and searches again if the file disappears. A separate in-memory directory listing is refreshed when the projects directory changes. Missing files are checked again on the next scan. Including the current path in the reading cache keeps context, tool counts and cost history together through a rename.

The regression test failed on the merged build. It now checks repeated moves, a renamed project with subagent costs, new logs in existing and new folders, replacement, preferred paths and links outside the projects tree. The core suite passed AddressSanitizer and UndefinedBehaviorSanitizer. The isolated app build verified successfully and the reference PNGs stayed byte-identical.

In five local trials of 100 lookups with a synthetic log in the last of 48 folders, the median time per lookup fell from 0.418 ms to 0.067 ms. Directory listings fell from 100 to one and path checks from 4,900 to 247. The expected-path case stayed near 0.05 ms. These measurements cover log lookup only.

Changes are in `Context.m`, `Tests.m`, `docs/guide.md` and `UPGRADES.md`. Local `main` advanced to the PR #14 merge and the merged branch was removed locally and on GitHub.

### 2026-12-13 · Build a branch without replacing the installed app

Run `./build.sh --build-only` to compile, sign and verify a separate `build/Agent Display.app`. The script stages the bundle and its compiler outputs in a private temporary directory. A failed compile leaves both the installed app and the previous test copy intact. The plain build still updates the root bundle and `./restart.sh` still launches it.

The previous script silently ignored the flag and built the root app. The new script rejects unknown or extra arguments before creating any files. `./test-build.sh`, included in the full suite, exercises a checkout with spaces in its path, two different bundle versions, signature checks, output aliases, repeat builds and a deliberate compiler failure. The test never launches either bundle.

Local `main` advanced to the PR #13 merge and the previous branch was deleted locally and on GitHub.

### 2026-12-13 · Keep Claude context limits across display restarts

An empty Claude window table at launch could briefly turn a 400,000-token context bar into a 1,000,000-token bar. The app now saves validated Claude model IDs, limits and the start of the empty interval in an owner-only cache. A new process uses the remaining time from the same one-hour allowance. New values take priority immediately. Explicit windows and explicit 1M requests still win. Removing the configuration or reaching the deadline clears the stored limits.

A fresh-process test reproduced the original error. It now exercises multiple launches, malformed and empty files, the original expiry, changed values, removal, explicit overrides, filtering, file permissions and an unavailable cache. The core suite also passed AddressSanitizer and UndefinedBehaviorSanitizer. The reference PNGs stayed byte-identical.

Changes are in `Context.h`, `Context.m`, `Main.m`, `Tests.m`, `README.md`, `docs/guide.md` and `UPGRADES.md`. Local `main` advanced to the PR #12 merge and the previous branch was deleted locally and on GitHub.

### 2026-12-13 · Show Antigravity Desktop and its workers

The **Show Antigravity** menu option starts on and remembers its state. A purple section appears while the desktop app runs. Open projects show active worker counts, and attached workers get separate cards with their project, step count and state. A parent can be idle while a worker is busy. Antigravity contributes no dollar estimate because the local index lacks reliable token usage. The clock shows a partial estimate when other providers have priced usage.

The scanner checks the main process, held conversation locks and selected summary fields. Tests cover startup, an idle index without SQLite sidecars, live updates, killed and historical workers, waiting states, reattachment to a new app process and the saved toggle. A full local run passed 25 checks. The core suite passed AddressSanitizer and UndefinedBehaviorSanitizer. Twenty layouts with up to 26 sessions matched the reference USB rotation. The two-provider examples stayed byte-identical to the daily-cost update.

The locally signed build was verified with Antigravity Desktop 2.40.0. The panel showed the main session and three workers alongside both existing providers. Changes in working state and step counts reached the panel with zero USB faults. The first restart encountered macOS error -600 after the previous app exited. A fresh background launch succeeded. The repository uses only fictional session images.

### 2026-12-13 · Show today's estimated cost on the panel

**Est. today** shares the clock column with the time. The menu and the display use the same daily total across open sessions. Each card keeps its lifetime estimate. Missing prices mark the total with a plus sign. A dash means no session has a priced reading.

The tests check both providers, session removal, amounts under a cent, missing data and partial estimates. Render comparisons keep the provider strip and approval banner unchanged when only the total changes. The example images use fictional data. Local `main` advanced to the PR #11 merge and the merged branch was deleted locally and on GitHub.

### 2026-12-13 · Restore Codex threads resumed from another client

A thread originally opened in a terminal kept its terminal label when it resumed from a phone. The scanner matched one terminal to one thread and hid the other active thread in the same project.

The scanner now compares the creation time of the held writer lock with the last terminal marker. When the marker predates that lock by more than the three-second launch allowance, a turn starting in the lock’s creation second or later makes the thread visible independently. A new terminal attachment restores normal process tracking. This uses metadata the scanner already reads. Reusing the same lock or switching clients within the launch allowance can still be ambiguous.

Changes are in `Agents.m`, `Tests.m`, `README.md`, `docs/guide.md` and `UPGRADES.md`. After PR #10 merged, local `main` advanced to the merge and the merged branch was deleted locally and on GitHub.

The regression test failed on the merged build. It now covers a stale turn, an unavailable state database, two threads sharing a project, a cold scan, a pending approval, archiving, releasing the writer, returning to a terminal and killing it. All 22 local checks passed, including the offline review. The core suite also passed AddressSanitizer and UndefinedBehaviorSanitizer. The build, signature check and preview passed. Reference PNGs were byte-identical.

On the same local data, the two scanners returned two and three Codex sessions respectively. The existing sessions kept their tool counts, context and costs. The USB panel acknowledged a frame with the restored card and zero faults. Live captures remain local.

### 2026-12-13 · Add a lower frame rate option

Choose **Lower frame rate** beside **Reduce motion** to run active animations at 10 fps. The default is 15 fps. The app saves the choice and reschedules the existing timer on the render queue. Animation timing, eight-second page rotation and session checks keep their original pace. The status command reports the selected target in `animationFPS`.

The changes are in `Main.m`, `MenuTests.m`, `README.md`, `docs/guide.md` and `UPGRADES.md`. After PR #9 merged, local `main` advanced to the merge and the merged branch was deleted locally and on GitHub.

All 21 local checks in `./test.sh` passed, including preference restoration, pause, reduced motion and the offline review. The build and preview passed. The reference PNGs stayed byte-identical. A timer probe measured 14.96, 9.99 and 14.97 fps while toggling the option on and off.

With three cards on the panel, two short samples gave the following results. Both runs had zero USB faults. CPU use varies with the workload. The app returned to its default setting after the test.

| Setting | Sample | USB frames per second | Scans per second | CPU use as a share of one core |
| --- | ---: | ---: | ---: | ---: |
| Lower frame rate | 8.20 s | 10.00 | 0.98 | 20.7% |
| Default | 8.07 s | 14.99 | 0.99 | 32.0% |

### 2026-12-13 · Warn before Claude compacts

The context bar turned yellow at 85% and red at 95% of the window for every session, but Claude Code auto-compacts at about 92% of its window. A Claude bar rarely turned red before compaction cleared it. As approved, Claude bars now turn yellow at 75% and red at 85%, while Codex keeps 85% and 95%, because Codex's reported window already excludes its reserve. The thresholds live in a new `contextLevel` function in `Board.m`, which works in whole percents so the result is exact on any window size; the Codex results are mathematically unchanged.

- **Files:** `Board.h`, `Board.m`, `Tests.m`, `README.md`, `docs/guide.md`, `UPGRADES.md`
- **Verified:** A new "Context colors" test checks nine boundary cases for both providers, plus a missing count. It failed before the change (no `contextLevel`) and passes after. A before/after render of Claude cards at 50%, 80% and 88% shows peach, peach and yellow becoming peach, yellow and red. `./docs/screenshots.sh` output is byte-identical, so the examples didn't change. `./test.sh` passes all 20 groups, `./build.sh` has no warnings, and `./preview.sh` renders. With the panel connected, the relaunched app reached `Live` with no faults, a Codex card at 95.5% showed red and a Claude card at 70.7% stayed peach.
- **Also logged:** PR #8 (today's cost in the menu) merged and its branch was deleted. You chose a menu toggle for a lower frame rate, now backlog item 1.

### 2026-12-13 · Show today's estimated cost in the menu

The cost menu only listed each open session's lifetime estimate, so there was no way to see what a day of work cost. Each session's ledger in `Costs.m` now also adds every request's cost to the local calendar day in the request's own log timestamp. Timestamps are parsed by hand, because a history backfill can hold many thousands of rows. Requests without a timestamp count only toward the total. `SessionCost` gains a `today` amount, and **Estimated token costs** opens with "Today so far: $X USD across open sessions", marked with `+` when any estimate is partial. The board is unchanged.

- **Files:** `Costs.h`, `Costs.m`, `Main.m`, `Tests.m`, `MenuTests.m`, `docs/guide.md`, `UPGRADES.md`
- **Verified:** A new "Today's cost" test gives a Claude session three equally priced requests (today, two days ago, and untimed) plus a Codex request from today. It requires the totals to include all of them and today's amounts to include only today's. A new menu check requires the "Today so far" line to sum the sessions and carry the partial marker. Both failed before the change (there was no `today`) and pass after. `./test.sh` passes all 19 groups, `./build.sh` has no warnings, and `./preview.sh` renders. A probe against local sessions gave today amounts no larger than each session's total.
- **Also logged:** PRs #6 (incremental Codex tool counts) and #7 (narrow header count) merged, and all merged branches were deleted locally and on GitHub. The test suite takes about 19 seconds on a lightly loaded Mac, so the slow-tests item was dropped. A frame measurement reworded the frame-rate item.

### 2026-12-13 · Keep the state count in a narrow header

With two Codex cards and one Claude card, the Claude part of the header is about 315 px wide. It showed only "Claude 1", because the provider name and count used the space and any section under 424 px skipped the state counts, so a working session didn't show as working. `headerGroup` now checks whether the first state count fits, using the same rule as its drawing loop (a label may shrink to 84%). If it doesn't fit, it drops the provider name and keeps the icon, the count and the state, for example "✱ 1 · 1 working". If even that doesn't fit, the header stays as before. Wide headers are unchanged.

- **Files:** `Board.m`, `Tests.m`, `docs/guide.md`, `UPGRADES.md`
- **Verified:** A new check in the banner tests renders the header for one working and one idle Claude session next to two working Codex sessions, and requires them to differ. It failed before the change (both read "Claude 1") and passes after. A before/after render of the same header shows "Claude 1" becoming "✱ 1 · 1 working". `./docs/screenshots.sh` output is byte-identical, so the wide examples didn't change. `./test.sh` passes all 18 groups, `./build.sh` has no warnings, and `./preview.sh` renders. With the panel connected, the relaunched app reached `Live` with no faults; an approval banner covered the header during the capture.
- **Also logged:** PR #5 (window-table hold on `main`) merged.

### 2026-12-13 · Count Codex tool calls incrementally

Every scan re-counted the current Codex turn's tool calls with a query that read each item's `item_type`. That column sits after the large `item_json` column and has no index, and the database is reopened each scan, so SQLite read every row's JSON overflow pages from disk once a second. A turn with more than 10,000 items made that the largest cost in the scan. `readCodex` now keeps, per thread, the turn ID, row count, highest `rollout_ordinal` and tool count. Each scan runs an index-only query for the row count and highest ordinal, then reads only rows past the last seen ordinal. If the new rows don't account for all of the growth (a rewind, a row inserted out of order) or the turn changes, it recounts the turn. Item types are set when an item is inserted; none of the 20,199 local items had an empty type.

- **Files:** `Agents.m`, `Tests.m`, `UPGRADES.md`
- **Verified:** New checks in the Codex request test append tool rows, insert one below the highest ordinal, delete rows (a rewind), swap a row while keeping the count, and lower the highest ordinal. Each must match a full count. As a speed change, they passed before and after. A benchmark of 20 full scans against local data measured 276 to 487 ms per scan before and 20 to 36 ms after, with identical tool counts. `./test.sh` passes all 18 groups, `./build.sh` has no warnings, and `./preview.sh` renders. With the panel connected, the relaunched app reached `Live` with no faults, and a captured frame showed two approval requests correctly. Live CPU (28 to 34%) was measured with the Mac's load average near 200, so it isn't comparable with earlier readings.
- **Also logged:** PR #3 (frame rotation) merged. PR #4 merged into its base branch instead of `main`, so PR #5 re-files the same commit against `main`.

### 2026-12-13 · Hold the window table through a brief empty spell

On 2026-12-13, Claude Code emptied its cached per-model window table at 6:28 PM and refilled it at 6:41 PM, so Claude cards showed 1,000,000 instead of 400,000 for 13 minutes. `configuredWindow` now keeps the last full table when the config parses but the table is empty or missing. The hold lasts up to an hour, measured from the config file's modification time when the empty table first appeared. After that, the display trusts the empty table and uses the model default, so a real end to the cap shows up within an hour. A deleted config file still clears the table at once.

- **Files:** `Context.m`, `Tests.m`, `docs/guide.md`, `UPGRADES.md`
- **Verified:** The "Claude windows" test now empties the table and requires 400,000 to hold, back-dates the file by 30 minutes (still held) and then by 62 minutes (falls back to 1,000,000), then refills and empties the table again. It failed at the first hold check before the change and passes after. `./test.sh` passes all 18 groups, `./build.sh` has no warnings, and `./preview.sh` renders. With the panel connected, the relaunched app reached `Live` with no faults and showed the 400,000 window.

### 2026-12-13 · Rotate frames with a pixel copy

The app used 34 to 38% of a CPU core while agents were working. A 5-second sample showed the biggest single cost was the 90° rotation in `encodeFrame`, which drew each 1920 × 480 board through Core Graphics' general image path on every frame. Frames from `drawBoard` are now rotated with Accelerate's `vImageRotate90_ARGB8888`, a direct pixel copy. Any other image still takes the original drawing path. Rotation went from about 9 ms to about 1 ms per frame, which saves roughly 120 ms of CPU each second at 15 fps. The JPEG sent over USB is unchanged byte for byte. Accelerate is a system framework, so no dependency was added.

- **Files:** `Board.m`, `Tests.m`, `build.sh`, `test.sh`, `preview.sh`, `docs/screenshots.sh`, `UPGRADES.md`
- **Verified:** A new "Portrait frames" check renders 13 layouts (0 to 28 sessions, paging and animation frames) and requires each shipped JPEG to equal one made with the original rotation, byte for byte. It passed before and after the change, so it guards the payload rather than failing first, because the change is about speed. A side-by-side benchmark in one process measured 8.4 to 11.3 ms for the old rotation and 0.9 to 1.1 ms for the new one. `./test.sh` passes all 18 groups, `./build.sh` has no warnings, `./preview.sh` renders, and the example screenshots are byte-identical. With the panel connected, the relaunched app reached `Live` with no faults, a captured USB frame looked correct, and CPU measured 24 to 30% (the session mix differed from the earlier measurement).
- **Also logged:** PRs #1 (per-model Claude window) and #2 (acronyms in names) were merged.

### 2026-12-13 · Keep acronyms in session names

Session names re-cased every all-caps word, so a Claude session the user named with an acronym (for example "QA2") appeared as "Qa2", and folders like `SDK-kit` became "Sdk Kit". `shortLabel` now keeps an all-caps word that contains a digit or has at most three characters. Longer shouted words are still title-cased, so all-caps Codex thread titles (for example "ORBIT TRAIL") still read as "Orbit Trail". Lowercase words are capitalized and mixed-case words are left alone, as before.

- **Files:** `Agents.m`, `Tests.m`, `UPGRADES.md`
- **Verified:** A new check in the Claude registry test (chosen name, shouted name, folder acronym) failed before the change and passes after. `./test.sh` passes all 16 groups, and `./build.sh` has no warnings. In `./preview.sh` the acronym name now keeps its capitals while all-caps Codex titles stay title-cased. `./docs/screenshots.sh` output is byte-identical, so the example images didn't change. Labels don't touch USB or the live loop.
