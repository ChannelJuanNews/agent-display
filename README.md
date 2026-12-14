# Agent Display

See which **Codex**, **Claude Code** and **Antigravity Desktop** sessions are working, which are idle, and which need an answer. Agent Display runs in the macOS menu bar and draws a live dashboard on a **LIAN LI 8.8″ USB screen**.

[![Four sessions in motion. The iOS client requests approval, then resumes work.](docs/images/activity.gif)](docs/images/overview.png)

[Full-resolution screenshot](docs/images/overview.png) · [Approval alert](#when-an-agent-needs-you) · [Twelve sessions](#when-the-screen-fills-up) · [User guide](docs/guide.md)

## Get started

Build on a Mac running **macOS 13 or later** with the Xcode Command Line Tools installed. If `xcode-select -p` reports that the tools are missing, run `xcode-select --install`. The app uses macOS frameworks and the system SQLite library.

Connect one LIAN LI 8.8″ panel with USB ID `1CBE:A088`. From the repository root, run

```sh
./build.sh
open "./Agent Display.app"
```

Look for the terminal icon in the menu bar. Choose **Open sessions** to check the roster. Start Codex, Claude Code or Antigravity Desktop on the same Mac and its card should appear on the next scan.

To reduce CPU use, choose **Lower frame rate** in the menu bar. This switches active animations from 15 to 10 fps. Agent Display remembers the setting and still checks sessions about once a second.

**Trying it without a screen?** Run `./preview.sh` and open `build/board.png` for a snapshot of your local sessions. For fictional examples that read no session data, run `./docs/screenshots.sh`.

## Reading the display

**Est. today** under the clock shows the estimated token cost since local midnight across open sessions, including other pages. Closing a session removes its share. A `+` means the total is partial. A dash means no estimate is available.

After the first scan, Agent Display keeps a [private local cost cache](docs/guide.md#estimated-token-cost) so restarts can pick up new usage without rereading each open session’s full history.

Codex and Claude cards show a project name, a short thread or terminal ID, the current state and its duration. The context bar turns yellow at 85% and red at 95%, or at 75% and 85% for Claude so it warns before Claude Code auto-compacts. If Claude temporarily clears its model limits, the display [remembers the last known windows](docs/guide.md#reading-the-token-display) for up to an hour across restarts.

**Tool calls** counts actions in the current or most recent turn. **API est.** estimates the session's token cost in USD using the rates in [Costs.m](Costs.m). Your actual bill can differ.

Claude cards can recover the latest token count even after a large tool result. If a long turn prevents a full tool count, a `+` after the number of calls marks the minimum observed.

**Closing a terminal clears its card** on the next successful scan, typically within a second. Idle terminals stay visible. If you resume a Codex thread from another client such as your phone, its card can return when a new turn starts on this Mac. See [session detection](docs/guide.md#session-detection) for details and limits.

### Antigravity Desktop

![Two Antigravity cards with step counts beside Codex and Claude sessions](docs/images/antigravity.png)

**Show Antigravity** is on by default. Its purple section appears while the desktop app runs and disappears when it quits. Turn the option off to hide the section. Agent Display remembers your choice.

Open conversations, unfocused conversations with active background tasks or subagents, and live swarm workers each get their own card. When a conversation's local transcript is present, cards show token usage (yellow at 85%, red at 95%), current-turn tool calls, live activity, and **API est.** using Gemini 4 standard rates, and contribute to **Est. today**. Conversations without a transcript fall back to step counts and worker/project metadata, and mark **Est. today** with `+`. Pending approvals, questions, and artifact reviews read from Antigravity's waiting steps trigger the yellow **Needs you** banner even while the run status remains running.

### When an agent needs you

![A yellow banner identifies Claude's iOS Client in Terminal 01 and asks for approval.](docs/images/approval.png)

The yellow banner names the session and the action it needs. Reply in the original terminal or app. With several pending requests, the banner rotates every four seconds. Enable **Chime when input is needed** for an audible alert.

### When the screen fills up

![Six Codex sessions and six Claude Code sessions arranged in two rows.](docs/images/twelve-sessions.png)

The layout fits up to twelve sessions at once. Extra pages rotate every eight seconds. Requests remain visible in the header even when their card is on another page.

All examples above use the application's renderer with fictional sessions, IDs and usage figures.

## Check the connection

```sh
"./Agent Display.app/Contents/MacOS/AgentDisplay" --status
```

With the app running, check for `Live` in `state` and an increasing `acknowledged` count. The app retries after a disconnect or wake.

| Symptom | What to check |
| --- | --- |
| Waiting for LIAN LI | Connect one supported panel with a USB data cable. Choose **Reconnect screen**. |
| Display busy or in use | Quit any other app driving the panel, then reconnect it from the menu. |
| Frozen image | Select **Resume updates** if paused. The panel can retain its last frame after the app quits. |
| Missing session or alert | Check **Open sessions** and the `warning` field. For Antigravity, check **Show Antigravity** too. [The guide](docs/guide.md#session-detection) lists the local files and detection limits. |

## Develop and test

To check a branch while the panel is running, use `./build.sh --build-only`. It creates a signed test copy in `build/Agent Display.app`. The app driving the screen keeps running, and `./restart.sh` still points to the copy at the root of this checkout.

| Command | Result |
| --- | --- |
| `./test.sh` | Runs session, exit, alert, usage, rendering, menu and build isolation tests without sending frames to USB. |
| `./build.sh --build-only` | Compiles, signs and verifies a test bundle under `build/`. |
| `./build.sh && ./restart.sh` | Replaces the root `Agent Display.app` with a build from the current branch and relaunches it. |
| `./docs/screenshots.sh --motion` | Regenerates the example PNGs and the seven-second GIF. The GIF requires FFmpeg. |
| `./capture.sh my-frame` | Saves a USB-acknowledged frame and status under `review/frames/`. Requires the running app, a connected screen and ImageMagick. |

[Main.m](Main.m) manages the menu and refresh loop. [Agents.m](Agents.m) and [CodexMonitor.m](CodexMonitor.m) track local sessions and pending input. [Context.m](Context.m) and [Costs.m](Costs.m) read usage. [Board.m](Board.m) draws the 1920 × 480 layout, and [Panel.c](Panel.c) sends it to the panel as a rotated JPEG.

## Privacy

The app reads local session metadata, usage logs and process information. It never approves requests, sends replies or stops agents. It needs no API key or cloud service. **Live screenshots can reveal project names, session IDs and estimated costs.** Git ignores local captures, generated reviews, the app bundle and build outputs.

See the [user guide](docs/guide.md) for menu controls, token calculations, privacy details and [USB protocol credits](docs/guide.md#usb-protocol).
