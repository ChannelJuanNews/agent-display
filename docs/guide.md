# Agent Display user guide

[Build and setup](../README.md#get-started) · [Menu bar](#menu-bar) · [Session detection](#session-detection) · [Screenshots](#screenshots-and-recordings) · [Utilities](#local-utilities)

## Menu bar

Open **Agent Display.app** to run the local Claude, Codex and Antigravity dashboard on the LIAN LI 8.8″ USB panel. The Mac menu bar shows a terminal icon when no one needs input and a bell with a count while requests are pending. The app runs until you quit it or log out. It installs no login item.

- **Open sessions** puts requests first, then lists the other sessions with status, context usage and tool calls.
- **Estimated token costs** opens with **Today so far**, the estimated cost of requests made since local midnight across open sessions, then lists the estimated US dollar cost and request count for each open session. Claude totals also show the share from local subagent logs. Each request counts toward the day in its own log timestamp. Closing a session removes its share from today's total.
- **Show tool calls** toggles the number of calls in each agent's current or last turn. Requests for input stay visible either way.
- **Show Antigravity** includes the local desktop app, its open sessions and their current workers. It starts on. Switching it off stops Antigravity scans and removes its cards and alerts. The app remembers this choice.
- **Chime when input is needed** plays a single sound when a request appears or changes kind. It starts off. The app remembers your selection.
- **Pause updates** freezes the last frame and releases the USB connection. Resume to refresh the display.
- **Reduce motion** slows the display to about one frame per second at either frame rate. Turn it off to resume the selected frame rate.
- **Lower frame rate** draws active animations at 10 fps to reduce CPU use. It starts off and the app remembers your choice across launches. Turn it off to return to 15 fps.
- **Reconnect screen** reopens the panel. The app also retries after unplugging the panel or waking the Mac.
- **Quit Agent Display** releases the USB device and ends the app. The panel may retain the last visible image until it loses power.

## Dashboard

At either frame rate, the app checks for sessions and input requests about once a second. Animation slows when no one is working or waiting. Up to twelve sessions fit at once. Larger lists rotate every eight seconds.

The header shows each provider's session count and what those sessions are doing, such as **2 working**. When a provider's section is narrow, its name is dropped and its icon stays, so the state still fits.

### When an agent needs you

The yellow **Needs you** banner shows the provider, session name, terminal or thread ID, and what to do. Look for **Answer question**, **Approve or deny**, or a prompt to check the session. The highlighted card shows how long the request has been waiting. Answer in the original session. The banner clears when the request clears, and the normal turn timer returns. If several agents need you, the banner cycles through them every four seconds, including agents on other pages.

- For Codex, the display checks [runtime status](https://learn.chatgpt.com/docs/app-server#track-thread-status-changes) for `waitingOnApproval` and `waitingOnUserInput` over the local Unix socket at `~/.codex/app-server-control/app-server-control.sock`. It requests only thread metadata with `includeTurns: false`. It never subscribes to a thread, sends an answer or approves work. If the socket is unavailable, the display uses any explicit waiting states in the local history and warns that live Codex alerts are offline.
- For Claude, the display uses the local session status and the [waiting reason](https://code.claude.com/docs/en/agent-view#list-sessions-as-json) when available. It uses a generic prompt if the reason is unavailable.
- For Antigravity, the display inspects numeric and enum waiting-step metadata in `conversation_summaries.db` (such as command/file/MCP/browser approvals, `ask_question` prompts, and artifact reviews) as well as any explicit waiting status, so pending prompts trigger the banner even when Antigravity reports the run as running or idle.

Alerts require a pending input signal. Ordinary idle time, long-running commands, and questions written in a completed chat reply do not trigger them. A request resolved between polls may never appear.

### Reading the tool count

**Tool calls** counts actions in the active turn. The last value stays visible when work stops. A new turn starts a fresh count. Codex counts tool events such as commands, edits, searches, and image views. Claude counts distinct tool-use IDs since the latest prompt, excluding tool results and child conversations. A trailing `+` marks a lower bound when the turn extends beyond the last 8 MiB or a very large list of content blocks could not be counted in full. A dash means the count is unavailable.

### Estimated token cost

**Est. today** appears under the clock, including during alerts. It matches **Today so far** in the menu and covers all open sessions since local midnight. Closing a session removes its share. A `+` means some usage could not be priced or a session has no estimate. A dash means no session has a priced reading. A known zero is shown as `$0.00`.

**API est.** shows what the tokens in the session's local history would cost at published standard API rates in USD. It includes earlier turns and survives compaction. This estimate is independent of your subscription, included credits, negotiated rates, priority or regional premiums, and account invoices. Tool services, searches and other non-token fees are excluded. A dash means there is no priced usage available. An amount ending in `+` includes only the part that could be priced.

- **Codex** uses changes in cumulative token counters and the model in each turn. The reader separates ordinary input, cached input, cache writes and output. Reasoning counts once as part of output. It ignores duplicate snapshots and prices prompts over 272,000 tokens at the applicable long-context rates per request. Cache writes use the 30-minute price when retention is unspecified.
- **Claude** uses each API response once, even if multiple assistant blocks or subagent files contain it. It includes both five-minute and one-hour cache writes, cache reads, ordinary input and output. The parent includes the local subagents in its session directory. Haiku 5.5 applies the higher rate above 100,000 input tokens per request.

- **Antigravity** reads `PLANNER_RESPONSE` usage records from `~/.gemini/antigravity/brain/<id>/.system_generated/logs/transcript.jsonl`, deduplicated by `step_index`, pricing uncached input, cached reads, and output tokens at standard global Gemini 4 rates (or matching Claude/GPT rates when selected). Each open card prices its own transcript so active workers are not double-counted. Legacy conversations without a transcript mark **Est. today** with `+`; an idle app placeholder with no open conversations does not.

The rate table in [Costs.m](../Costs.m) ships with the app. When updating it, consult [OpenAI pricing](https://developers.openai.com/api/docs/pricing), [GPT-6.3 Astra long-context rates](https://developers.openai.com/api/docs/models/gpt-6.3-astra), [Claude pricing](https://platform.claude.com/docs/en/about-claude/pricing), and [Gemini API pricing](https://ai.google.dev/gemini-api/docs/pricing). Rates can change. Missing or deleted history and unlogged requests can affect the estimate.

The first launch reads the available cost history once. On a restart the app checks the saved file positions and totals against the current roster. For matching logs it resumes at the saved position and processes any new data, including a record that was only partly written. The scanner still checks for changes about once a second. Closing a session removes its contribution and its saved tally.

The check uses file identity, length, timestamps and small samples from the beginning and previous end of each log. A replacement, truncation or failed check causes a fresh calculation for that session. A changed pricing table or time zone invalidates older totals. This assumes normal append-only logs. A manual edit confined to the middle of a log followed by an append can evade the sample check. To force a full calculation, quit the app, remove only the token-cost cache described below and reopen the app.

### Reading the token display

Antigravity cards show **Tokens** (`used / window`), **Tool calls**, and **API est.** when `~/.gemini/antigravity/brain/<id>/.system_generated/logs/transcript.jsonl` is available, with **used** computed as `input_tokens + cache_read_tokens` against the model's 1,000,000-token window (yellow at 85%, red at 95%). Subtitles retain active worker counts, subagent project names, live tool activity, and background task counts. Legacy conversations without a transcript fall back to **Steps** and mark **Est. today** with `+`.

**Tokens** shows the latest **used / window** counts for each session. The continuous bar below the numbers is the fraction used. For Codex it turns yellow at 85% and red at 95%. For Claude it turns yellow at 75% and red at 85%, because Claude Code auto-compacts at about 92% of its window and the bar should warn first.

The display checks for new data once per second. Counts change when an agent writes a new usage record and can drop after compaction. A dash means a reading is unavailable. These counts describe the current context, independent of cumulative billing and subscription limits.

- **Codex** uses the latest `last_token_usage.total_tokens` and `model_context_window` from the active thread's rollout. The denominator is the usable size Codex reports for that thread. After a compaction boundary it waits for a fresh count.
- **Claude Code** adds the last request's input, cache-read and cache-creation tokens, following the [Claude Code status line definition](https://code.claude.com/docs/en/statusline#context-window-fields). A newer compaction record takes precedence with its `postTokens` count. An explicit size or `[1m]` request takes priority. Otherwise the display checks the working window for that model in `~/.claude.json` before using the [model default](https://code.claude.com/docs/en/model-config#extended-context). For example, a model with a 1M capacity may have a 400,000-token working window.

If Claude temporarily empties its window table, Agent Display keeps the last known limits for up to one hour, including across restarts. The hour starts at the modification time of the first empty configuration the app sees. Later empty rewrites and restarts do not extend it. Fresh values take effect on the next scan. Deleting the configuration clears the saved limits. If the app has never seen a valid table or the cache is unavailable at launch, it uses the usual model defaults until the table returns.

**Long Claude sessions.** A large tool result can push the most recent token reading far back in the log. The display searches farther back for that reading when necessary. A newer compaction still takes priority. If Claude reports no post-compaction count, the display waits for the next reading before showing usage again. The context count can be available even when the tool count is partial.

### Session detection

When you quit or kill a terminal agent, its card, alerts, and cost entry clear on the next successful scan, usually within a second. Leaving a terminal idle keeps the session visible. The display never stops an agent or changes its history.

**Claude** reads `~/.claude/sessions` and checks the registered process ID, owner and start time. It ignores exit records and processes that have already exited, even when their registry file remains. A terminal number or process ID distinguishes duplicate names. Shell mode has its own label.

If you resume a Claude session from a different folder, Agent Display checks the expected log path first on every scan. It then tries the last folder where it found that session ID. If the log moves again, the scanner searches the other project folders and updates the path used for context, tool counts and token costs. A log that appears later can be picked up on the next scan.

The scanner keeps recent folder matches and project directory listings in memory. It refreshes the listing when the projects directory changes. If a log is still missing, it checks the candidate paths again because a new file in an existing folder can appear without changing the parent directory. These lookup hints are never saved to disk.

**Antigravity Desktop** uses the main process identified by `~/Library/Application Support/Antigravity/SingletonLock`. Agent Display checks the owner, process name and liveness, so helper processes do not become cards. The purple section disappears when the main app exits. This integration targets the local Mac desktop app, tested with version 2.40.0.

Held locks in `~/.gemini/antigravity/presence` identify focused conversations. The scanner reads selected metadata columns and numeric/enum fields from `raw_summary` in `~/.gemini/antigravity/conversation_summaries.db` in read-only mode, skipping archived rows, killed workers, and internal non-agent trajectories (such as commit-message or knowledge generation). Unfocused top-level sessions stay visible while running, waiting for input, running background tasks, or hosting active subagents or swarm workers (including depth-2 helpers), and map canceling, interrupted/user-canceled, and error termination reasons to **Working**, **Paused**, and **Error** respectively. A worker can be working while its parent is idle. The display never reads or retains conversation titles, previews, messages, commands, or prompt bodies.

If the index briefly becomes unavailable, the last good reading for that app launch can stay visible for up to four seconds. A single app card appears when no session is active or details are unavailable. Check the `antigravity` count and `showAntigravity` setting in `--status` for diagnostics.

**Codex** can keep a thread locked in its shared server after the terminal closes. For terminal sessions the display matches the working directory and attachment times to a live Codex terminal, then tracks the process ID and launch time together. This keeps two terminals in the same project separate. It uses file timestamps under `~/.codex/tui-thread-reference-capabilities` when present. A resumed session can reappear when it attaches again. Background work may continue in the server after its terminal card disappears.

**Resuming from a phone or another client.** Codex keeps the original terminal label on a thread. If the local server creates a new writer lock more than three seconds after the last terminal marker, Agent Display checks for a turn that started in the lock’s creation second or later. Once confirmed, the card follows that held lock independently of other terminals in the project. Returning to a terminal updates the marker and restores normal terminal exit tracking.

This check uses local timestamps. Opening an old conversation without starting a turn may leave the card hidden. A client switch that reuses the same lock or happens within the three-second startup window can be indistinguishable from continued work in the original terminal.

Matching is inferred because Codex doesn't put a terminal process ID in the writer lock. Sessions reopened from another directory or several terminals started together can be ambiguous. For other clients, older schemas without terminal metadata, or an unavailable process list, the display falls back to held locks in `~/.codex/thread-writer-locks`. The scanner reads `~/.codex/state_5.sqlite` and `~/.codex/thread_history_1.sqlite` in read-only mode and skips archived threads.

The short activity labels use recent event categories and may lag the underlying task. The clock shows the local time on this Mac. The timer shows how long the current state or turn has lasted.

### Data and privacy

The running app saves Claude model IDs, positive token limits and the start of any temporary fallback in `~/Library/Caches/com.juan.agent-display/claude-windows-v1.json`. Only your account can read the file. The cache contains no session paths, prompts, usage history or account data. If the cache cannot be written, the in-memory fallback still works until the app quits. The preview and inventory utilities only read the cache.

The owner-only file `~/Library/Caches/com.juan.agent-display/token-costs-v1.cache` holds open-session cost totals, daily subtotals, numeric pricing state, file metadata and hashes for log checks and duplicate detection. It contains no raw paths, session or message IDs, prompts or replies. The app batches ordinary changes for up to 30 seconds and saves when sessions close. The cache is limited to 16 MiB. Missing, unusable or damaged cache data falls back to the logs. The preview and inventory utilities calculate costs independently.

Cloud-only agents, closed conversations, background helpers and unregistered processes are outside this view. The local schemas may change in a future release of either CLI. The display shows session labels, project folder names and identifiers. Keep those in mind when sharing a screenshot.

The context reader walks the local JSONL files under `~/.codex/sessions` or `~/.claude/projects` backward in 32 KiB blocks. Codex context and Claude tool counts use the last 8 MiB. For Claude context, the search can continue to the start of the file. For records over 1 MiB it strips large payloads before decoding the remaining metadata. A malformed record or one that still exceeds 1 MiB after reduction can be skipped.

After a deep search, the reader can reuse the result in memory for small appends. It checks the file identity, samples at the beginning and previous end, and the newline boundary so an unfinished record can still be completed. The display does not retain message text or commands. It uses no internet service, installs no agent hooks, and leaves agent settings alone. It records basic health counters in a per-user temporary file for local checks.

## Screenshots and recordings

Run commands from the repository root. Choose a command according to the data you want to show.

| Command | Source | Output |
| --- | --- | --- |
| `./docs/screenshots.sh` | Fictional sessions from [screenshots.m](screenshots.m) | Three 1920 × 480 PNGs in `docs/images/` |
| `./docs/screenshots.sh --motion` | The same examples, including an approval request and a return to work | PNGs and a seven-second GIF, encoded with FFmpeg |
| `./preview.sh` | Local session data without opening USB | Landscape `build/board.png` and panel-oriented `build/board.jpg` |
| `./capture.sh my-frame` | The next frame acknowledged over USB by the running app | JPEG, rotated PNG and status JSON in `review/frames/` |

The capture script needs ImageMagick's `magick` command and a fresh filename. The JPEG contains the exact bytes sent to the display. The PNG shows that frame in landscape orientation. Neither captures the panel's brightness or reflections.

For a sequence of acknowledged frames, build the optional recorder and give it an unused output directory and a frame count.

```sh
mkdir -p build
clang -fobjc-arc -framework Foundation Record.m -o build/record
./build/record "build/recording-$(date +%Y%m%d-%H%M%S)" 60
```

The recorder saves numbered JPEGs and `times.json`. Use one capture or recording tool at a time because they share the same request slot. The app does not record continuously. Keep live captures out of Git.

### Optional design review

The original five-round review uses private captures. Its input data and generated HTML stay local. If you have `review/rounds.json`, `review/Agent-Display.mp4` and `review/frames/00.png` through `05.png`, run `python3 review/assemble.py` and open `review/Agent-Display-Review.html`. Choose **Compare** to drag between two frames. With Node.js installed, `node review/check.cjs` verifies the embedded media and controls.

## Local utilities

### Check a branch while the panel is running

Run `./build.sh --build-only` from the checkout. The script compiles in a temporary directory, signs the app locally and verifies the signature before publishing `build/Agent Display.app`. If compilation or signing fails, the previous test copy stays in place. The build leaves the installed bundle and its running process alone. You can verify the test copy again with `/usr/bin/codesign --verify --strict "build/Agent Display.app"`.

Use `./preview.sh` for an offline render. To put the current branch on the panel, run `./build.sh && ./restart.sh`. The plain build replaces `Agent Display.app` in the checkout root. Restart always uses that root path. The `--status` command reads the running app’s shared status, even when invoked through the test copy.

| Command | Purpose |
| --- | --- |
| `./build.sh --build-only` | Compile and verify an isolated app in `build/Agent Display.app`. |
| `./build.sh` | Build, sign and verify the root app used by `./restart.sh`. |
| `./test-build.sh` | Run both build modes and failure cases in a temporary checkout without launching an app. Included in `./test.sh`. |
| `./restart.sh` | Relaunch the copy in this checkout. If a different copy is running, quit it from its menu first. |
| `./test.sh` | Check cost estimates, tool counts, input alerts, context, compaction, normal exits, forced kills, layouts and native menus. The optional review check runs when its HTML and Node.js are available. |
| `"./Agent Display.app/Contents/MacOS/AgentDisplay" --status` | Read the most recent status snapshot from the running app. |

The status command reports the app version, process ID, timestamp, connection state and session counts. The `animationFPS` field gives the target for active animation (15 or 10). Check that `scans` increases as sessions refresh and `acknowledged` increases as the panel accepts frames. A growing `faults` count indicates repeated USB failures. The `warning` field reports unavailable data sources. A stale timestamp can mean the app is paused, asleep or no longer running.

Two fields describe the first scan after launch. `costStartupRestored` counts sessions that successfully resumed from the cache. `costStartupBytes` counts log bytes processed by the cost parser, excluding the small validation reads and the separate context checks. A value of zero is normal when all cost histories are unchanged.

## USB protocol

[Panel.c](../Panel.c) implements the LCD transport using the [Universal Screen LCD protocol reference by immortalbob](https://github.com/immortalbob/lian-li-universal-screen-protocol/blob/main/lianli-universal-screen-lcd.md) (CC BY 4.0) and [lian-li-linux](https://github.com/sgtaziz/lian-li-linux). It targets USB ID `1CBE:A088`. The app rotates the 1920 × 480 board into a 480 × 1920 JPEG buffer and leaves stored orientation, brightness, LED settings and firmware unchanged.
