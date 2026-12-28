<p align="center">
  <img src="Assets/Alcove.svg" width="100%" alt="Alcove — Give your agent a screen of its own." />
</p>

<p align="center">
  <strong>Native macOS virtual displays for the agent you already use.</strong><br />
  macOS 14+ &nbsp;·&nbsp; Swift and AppKit &nbsp;·&nbsp; MCP and CLI &nbsp;·&nbsp; Experimental
</p>

<p align="center">
  <a href="#why-alcove">Why Alcove</a> &nbsp; / &nbsp;
  <a href="#quick-start">Quick start</a> &nbsp; / &nbsp;
  <a href="#connect-an-agent">Connect an agent</a> &nbsp; / &nbsp;
  <a href="#live-benchmark">Live benchmark</a>
</p>

## Why Alcove

Imagine you’re coding a checkout flow and want your agent to check the validation messages. Open a separate browser window on your test site and assign it to a **Space**. Alcove moves that window onto a virtual display. You keep your editor on your MacBook screen. When the agent needs a decision, the Space tab shows it.

- **Keep your desktop usable.** Inspect the virtual screen from the notch or keep a small picture-in-picture preview open beside your editor.
- **Stay in the same conversation.** Give your existing agent 12 local tools over MCP or the CLI. Alcove runs no model of its own.
- **Choose what the agent can do.** Select a window, approve the connection and review proposed button presses or text changes. Snapshots are opt-in.
- **Use less memory when you look away.** Visible previews of a Space share one capture stream. Closing the last preview stops capture. The virtual display stays connected.
- **Get the window back.** On completion, the default behaviour is to restore the window and disconnect the virtual display. Idle and maximum-duration limits also apply.

If you just need another display, choose **Virtual screen only**. If you want an agent to operate an app, assign a window.

## Quick start

Use a Mac with macOS 14 or later and a Swift 5.10+ toolchain with the macOS SDK. The app has no third-party runtime dependencies.

```sh
git clone https://github.com/abduljamac/Alcove.git
cd Alcove
make run
```

For a permanent install, quit Alcove and move `.build/Alcove.app` to `~/Applications` in Finder. Launch that copy before granting permissions.

1. Choose **New Space** and name it. Start with **1280×720 at 1×** for the lightest setting. At a given resolution, 2× has four times as many backing pixels.
2. Choose an existing window or start with a blank screen. Check the permissions and time limits, then select **Start Space**.
3. Click the Space tab to inspect it. Open PiP to keep watching, or close the preview to stop capturing. **Stop Space** disconnects the display.

| Shortcut | Action |
| --- | --- |
| ⌘N | New Space |
| ⌘O | All Spaces |
| ⌘K | Search Spaces |
| ⌥Space | Toggle the inspector |
| ⌥P | Open the current Space in PiP |

On a MacBook, the tab follows the camera’s width. Hover for a cue and click to open the preview. On a display without a notch, a small floating tab sits below the menu bar. **Hide Space Tab** in the menu bar keeps the shortcuts available.

## Connect an agent

Keep Alcove running. For an MCP client, run `make mcp-config` from the repository and add the generated entry to your client’s configuration. It prefers the installed copy in `~/Applications`, falls back to the build folder and uses the executable’s absolute path and the `mcp` argument. Reconnect the client, then try this request.

> Use alcove_start to request a Space named Checkout. Wait for my approval, inspect the window and report the visible validation messages. Ask me before changing anything.

For the CLI, use the same client name across commands in a session.

```sh
export ALCOVE_CLIENT=checkout
alcove="$HOME/Applications/Alcove.app/Contents/MacOS/alcove"
if [ ! -x "$alcove" ]; then alcove=".build/Alcove.app/Contents/MacOS/alcove"; fi
"$alcove" start Checkout "Check the empty checkout form"
"$alcove" list
```

Approve the request in Alcove. Use the ID from the first column in `"$alcove" status <id>` and `"$alcove" inspect <id>`, replacing `<id>` with the actual value. Run `"$alcove" --help` for all commands. To request access to a running, unassigned Space that has a window, use `attach` with its name.

### Permissions and limits

- **Screen Recording** enables local previews. A window snapshot can be returned to the agent only if enabled for the Space. The build uses ad hoc signing, so changing the binary may require renewed approval in System Settings.
- **Accessibility** enables window positioning and actions on exposed controls. Some apps expose few or no controls. Focus, dialogs and system notifications can still reach your main screen.
- **A Space shares your macOS login.** It uses your existing account and does not isolate the app from the rest of macOS. Use a dedicated window and a trusted agent. The agent can receive visible text and any snapshots you authorise. Its own data-handling settings still apply.
- **Virtual displays are experimental.** The display bridge uses private macOS APIs. OS updates can change their behaviour. If restoration fails, Alcove offers a cleanup retry.

## Live benchmark

**Alcove used 50.9 MB less app memory at idle on this Mac.** That is a 60.2% reduction relative to BetterDisplay’s median in this run. Both apps kept a 2560×1440 HiDPI virtual screen connected. Neither app was showing a preview.

| Idle, previews closed | Median memory | Observed range | Median CPU | Observed range |
| --- | ---: | ---: | ---: | ---: |
| Alcove 0.1.0 | 33.6 MB | 32.7–33.7 MB | 0.1% | 0.0–1.2% |
| BetterDisplay 5.4.2 | 84.5 MB | 84.4–84.6 MB | 0.3% | 0.2–4.1% |

**What changed when the preview opened?** With the gallery closed and a 384 × 280 point PiP window visible, the main process stayed around 34 MB. Continuously changing stopwatch digits raised the median CPU reading by 3.9 percentage points over the static desktop.

| Alcove preview | Median memory | Observed range | Median CPU | Observed range |
| --- | ---: | ---: | ---: | ---: |
| Desktop wallpaper | 34.1 MB | 34.1–34.4 MB | 0.9% | 0.8–2.0% |
| Running Clock stopwatch | 34.3 MB | 34.3–34.3 MB | 4.8% | 4.1–5.2% |

BetterDisplay’s installed Pro trial had expired and its PiP control was unavailable. The two preview rows measure Alcove alone. A paired PiP benchmark still needs a licensed copy. The stopwatch confirms changing content reached the preview. It cannot establish frame rate, input latency or which app is faster.

<details>
<summary>Method, raw readings and limits</summary>

28 December 2026 · Apple silicon MacBook · 18 GB unified memory · macOS 27.3 · [Alcove release build f039995](https://github.com/abduljamac/Alcove/commit/f039995b9fefaba17200d5246c9c10108525020a), before the notch redesign.

1. Keep one separate extended virtual display connected per app, using the existing BetterDisplay setting of 2560×1440 at 2×. Close the gallery, inspector, settings and PiP. Let activity settle.
2. In Activity Monitor, use the Memory tab with the % CPU column enabled. Read the two main processes in succession five times over 24 seconds. Record the median and range for each metric.
3. Leave BetterDisplay connected. Open only Alcove’s default PiP with the gallery hidden. Collect five readings over 22 seconds on a static desktop. Move Clock to the Alcove screen, start the stopwatch and collect five more readings over 25 seconds.

| Workload | Memory readings (MB) | CPU readings (%) |
| --- | --- | --- |
| Alcove idle | 32.7, 33.2, 33.6, 33.7, 33.6 | 0.1, 1.2, 0.0, 0.0, 0.6 |
| BetterDisplay idle | 84.5, 84.6, 84.5, 84.4, 84.4 | 0.2, 4.1, 0.2, 0.3, 3.4 |
| Alcove static PiP | 34.1, 34.1, 34.1, 34.1, 34.4 | 0.9, 1.0, 0.8, 0.8, 2.0 |
| Alcove moving PiP | 34.3, 34.3, 34.3, 34.3, 34.3 | 4.1, 4.5, 4.9, 4.8, 5.2 |

This was a short, simultaneous test on a working Mac. BetterDisplay was already running. Alcove had been relaunched. Filtering Activity Monitor, other apps and differences in app history can affect results. The measurements exclude helper processes, the agent, Clock and the shared macOS compositor. WindowServer alone fluctuated between 2.00 and 2.17 GB during the paired idle samples. The data cannot isolate the system memory saved by replacing one display or establish a sustained CPU advantage.

</details>

### CLI and MCP timings

The release helper was measured separately with `make benchmark`. This test covers the helper and stdio transport only. It excludes GUI actions, capture and model inference.

| Operation | Samples | Median | p95 | Peak child RSS |
| --- | ---: | ---: | ---: | ---: |
| CLI `--help`, warm launch to exit | 30 | 7.415 ms | 8.067 ms | 3.80 MiB |
| MCP `ping`, warm Python round trip | 1,000 | 0.020 ms | 0.031 ms | 4.27 MiB |

## How it stays light

- Swift and AppKit draw the interface. A small Objective-C bridge creates the virtual display.
- ScreenCaptureKit supplies frames directly to AVFoundation renderers. The gallery requests 480 × 270 at up to 2 fps. Active views request a size based on the view, capped at 1920 × 1080 and 60 fps. Those are configuration limits.
- **Resource use** in the menu bar shows the current app footprint and active streams on demand.
- The tab uses [AppKit’s visible frame](https://developer.apple.com/documentation/appkit/nsscreen/visibleframe), [safe area](https://developer.apple.com/documentation/appkit/nsscreen/safeareainsets) and camera-side rectangles. The black area over the camera gap ignores clicks. The controls stay below the menu bar. The inspector respects Reduce Motion.

Run `make test` for the protocol, access checks, preview demand and screen layout tests. The one Unix socket listener test requires a Mac environment that permits local socket binding.
