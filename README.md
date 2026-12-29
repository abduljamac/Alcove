<p align="center">
  <img src="Assets/alcove.svg" width="100%" alt="alcove. Give your agent a screen of its own." />
</p>

Give an AI agent a screen of its own. Ask it to do something in an app, and alcove opens that app on a virtual screen while yours stays clear. Watch from the notch, step in whenever you like, and get the window back when it finishes. The agent nudges you if something is wrong or it needs guidance.

<p align="center">
  <img src="Assets/Notch.png" width="776" alt="The alcove panel open below a MacBook camera. Claude Code asks for a Safari window, with a list of open windows and Start and Deny buttons." />
</p>

## Install

Needs macOS 14 or later. No password or admin rights.

```sh
curl -fsSL https://raw.githubusercontent.com/abduljamac/alcove/main/install.sh | bash
```

alcove opens and asks for two permissions. **Accessibility** lets it move windows and lets agents work in them. **Screen Recording** shows you the live preview. Without it agents still work, but you cannot watch.

alcove looks for a new version when it opens and every few hours, and installs it when no Space is in use. To look now, choose **Check for Updates…** in its menu.

## Connect your agent

Claude Code:

```sh
claude mcp add alcove -- "$HOME/Applications/alcove.app/Contents/MacOS/alcove" mcp
```

Codex:

```sh
codex mcp add alcove -- "$HOME/Applications/alcove.app/Contents/MacOS/alcove" mcp
```

For any other MCP client, add what this prints to its settings:

```sh
~/Applications/alcove.app/Contents/MacOS/alcove config
```

Then ask for something:

> Use alcove to check the validation messages on my checkout page.

That is all. The agent opens alcove if it is not running, opens the app if it is closed, and gets to work on a screen that fits the window. The notch tells you it has started. You are only asked for something if it cannot start, such as an app with no window to use.

## In the notch

Point at the notch to look inside and move away to close it. With nothing running, it hides behind the camera and offers a new Space. On a screen without a notch, a small tab appears while an agent is working.

Click it, or press ⌥Space, to keep it open and use the keyboard.

| Shortcut | |
| --- | --- |
| ⌥Space | Open or close the notch |
| ⌘↩ | Approve, or start |
| ⌃1 to ⌃9 | Switch Space |
| ⌥P | Keep watching in picture in picture |
| Esc | Close |

Nothing is captured while no preview is open. In one early build, alcove used about 34 MB of memory at idle.

## What the agent can do

| Tool | |
| --- | --- |
| `start` | Open an app on a screen of its own and read it, or get an empty screen |
| `inspect`, `read` | Read the window as text, or one long item in full |
| `set` | Fill in one or more fields |
| `press` | Press one control |
| `ask` | Nudge you when something is wrong or it needs guidance |
| `snapshot` | Take a picture of the window |
| `status`, `finish` | Check on a Space, or hand the window back |

Agents with their own tools for clicking and typing can use those instead. `start` tells them where the screen and window are. The same tools work in a terminal:

```sh
export PATH="$HOME/Applications/alcove.app/Contents/MacOS:$PATH" ALCOVE_CLIENT=checkout
alcove start Checkout "Check the empty form" --app Safari
alcove set 1.4="Ada Lovelace" 1.5="ada@example.com"
alcove press 1.9
alcove finish "Both messages appear"
```

`1.4` and the rest are references from the last time the window was read. Run `alcove --help` for everything.

## Before you rely on it

- **It is not a sandbox.** The window keeps your account and logins, and agents work in it without asking first. Anything running as you on this Mac can start a Space, so use agents you trust. To approve each change yourself, start the Space from Options and tick **Ask me before the agent changes anything**.
- **Some apps can't be driven.** alcove uses the controls an app exposes to Accessibility. A few expose none.
- **It is experimental.** The virtual screen depends on private macOS interfaces, which an update could break.
- **Updates must carry the same signature.** alcove only installs a new version signed with the same certificate as your copy. If you built your copy yourself, install releases by hand. Releases are not notarised by Apple yet.

## Build from source

```sh
git clone https://github.com/abduljamac/alcove.git
cd alcove
make install   # build and install to ~/Applications
make test
```

Needs a Swift 5.10 toolchain. There are no third-party dependencies.

[MIT licence](LICENSE)
