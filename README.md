<p align="center">
  <img src="Assets/Alcove.svg" width="100%" alt="Alcove. Give your agent a screen of its own." />
</p>

Give an AI agent one of your windows, on a virtual screen of its own. It reads and works in that window over MCP or the command line while your main screen stays clear. Watch from the notch, approve each change, and get the window back when it finishes.

<p align="center">
  <img src="Assets/Notch.png" width="776" alt="The Alcove panel open below a MacBook camera. Claude Code asks for a Safari window, with a list of open windows and Start and Deny buttons." />
</p>

## Install

Needs macOS 14 or later. No password or admin rights.

```sh
curl -fsSL https://raw.githubusercontent.com/abduljamac/Alcove/main/install.sh | bash
```

Alcove opens and asks for two permissions. **Accessibility** lets the agent use the window you choose. **Screen Recording** shows you the live preview, and is optional while the agent asks before each change. Run the same line again to update.

## Connect your agent

Claude Code:

```sh
claude mcp add alcove -- "$HOME/Applications/Alcove.app/Contents/MacOS/alcove" mcp
```

For any other MCP client, add what this prints to its settings:

```sh
~/Applications/Alcove.app/Contents/MacOS/alcove config
```

Then ask for something:

> Use Alcove to check the validation messages on my checkout page.

The notch drops down. Pick the window, press **Start**, and carry on with your own work.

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

Nothing is captured while no preview is open. In one early build, Alcove used about 34 MB of memory at idle.

## What the agent can do

| Tool | |
| --- | --- |
| `start` | Ask you for a window, then read it |
| `inspect`, `read` | Read the window as text, or one long item in full |
| `set` | Fill in one or more fields, after you approve the list |
| `press` | Press one control, after you approve it |
| `ask` | Ask you a question and wait for the answer |
| `snapshot` | Take a picture of the window, if you allow it |
| `status`, `finish` | Check on a Space, or hand the window back |

Each reply says what to do next, and waits for you when a decision is yours, so agents don't need to keep checking. The same tools work in a terminal:

```sh
export PATH="$HOME/Applications/Alcove.app/Contents/MacOS:$PATH" ALCOVE_CLIENT=checkout
alcove start Checkout "Check the empty form" --app Safari
alcove set 1.4="Ada Lovelace" 1.5="ada@example.com"
alcove press 1.9
alcove finish "Both messages appear"
```

`1.4` and the rest are references from the last time the window was read. Run `alcove --help` for everything.

## Before you rely on it

- **It is not a sandbox.** The window keeps your account and logins. Use an agent you trust, and a window you are happy to share.
- **Some apps can't be driven.** Alcove uses the controls an app exposes to Accessibility. A few expose none.
- **It is experimental.** The virtual screen depends on private macOS interfaces, which an update could break.
- **Updates may ask for permission again.** Releases are not notarised by Apple yet, so macOS can treat a new version as a new app.

## Build from source

```sh
git clone https://github.com/abduljamac/Alcove.git
cd Alcove
make install   # build and install to ~/Applications
make test
```

Needs a Swift 5.10 toolchain. There are no third-party dependencies.

[MIT licence](LICENSE)
