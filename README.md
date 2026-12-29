<p align="center">
  <img src="Assets/alcove.svg" width="100%" alt="alcove. Give your agent a screen of its own." />
</p>

Ask your AI agent to do something in an app, and alcove gives it a screen of its own to do it on. Yours stays clear. Look in from the notch whenever you like, step in if you need to, and get the window back when the agent finishes.

<p align="center">
  <img src="Assets/Screens.webp" width="100%" alt="Two screens. On the left, yours: you are writing code, and the notch says Claude Code is working in Safari. On the right, the agent's own screen, with a checkout page in Safari on it. Arrows show the window going there and coming back." />
</p>

## What it looks like

### You ask. It starts.

> Use alcove to check the validation messages on my checkout page.

There is nothing to set up and no window to pick. The agent opens alcove and the app if they are closed, moves the window to a screen that fits it, and gets to work. Point at the notch to watch it live.

<img src="Assets/Working.webp" width="100%" alt="The notch, open. A live picture of the checkout page is on the left. On the right it says Working, Claude Code, the task, the last thing it did, which was to press Continue, and a Take control button." />

### It nudges you when it needs you

> Use alcove to add my December receipts to the expenses page.

The agent carries on by itself until something is wrong or it needs guidance. Then the notch drops down.

<img src="Assets/Nudge.webp" width="100%" alt="The notch, dropped down a little. It says: Expenses. The taxi receipt has no date on it. Which day was it?" />

Answer right there and it picks up where it left off. The dots beside **Expenses** are two other agents, each on a screen of its own.

<img src="Assets/Question.webp" width="100%" alt="The notch, open on the Expenses Space. It says Waiting for you, Codex, and asks which day the taxi was. There is a box to type an answer in and a Reply button." />

### More to try

| Say to your agent | What happens |
| --- | --- |
| *Use alcove to compare these three flights in Safari.* | It reads the pages on its own screen while you carry on with yours. |
| *Use alcove to click through my web app and tell me what breaks.* | It works through the pages, and you can watch every step. |
| *Get an empty screen from alcove and use your own tools on it.* | It gets a blank screen to put windows on, and is told where that screen is. |

## Install

Needs macOS 14 or later. No password or admin rights.

```sh
curl -fsSL https://raw.githubusercontent.com/abduljamac/alcove/main/install.sh | bash
```

alcove opens and asks for two permissions:

- **Accessibility** lets it move windows, and lets agents work in them.
- **Screen Recording** gives you the live picture. Agents can also take pictures of the window they are working in. Without it they still work, but you cannot watch.

After that it keeps itself up to date, and never restarts while an agent is working.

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

## You stay in charge

| To | Do this |
| --- | --- |
| Look in | Point at the notch. Move away to close it. |
| Keep it open and use the keyboard | Click it, or press ⌥Space |
| Do a bit yourself, then hand it back | **Take control** |
| Pause the agent | **Ⅱ** in the notch, or **Pause all agents** in the menu |
| Stop it and get the window back | **■** in the notch, or on its picture in the alcove window |
| Clear away what has ended | **×** beside it in the alcove window, or **Clear all** |
| Keep watching while you work | ⌥P for picture in picture |
| Switch between agents | ⌃1 to ⌃8 |
| Approve each change yourself | Tick **Ask Me Before Agents Change Anything** in the menu |
| Stop agents taking pictures | Untick **Let Agents Take Pictures** in the menu |

After you stop an agent, it needs one click from you before it can start again, even if alcove was closed in between. On a screen without a notch, a small tab appears at the top while an agent is working.

## What the agent gets

alcove has no opinions about the work. It sets up the screen, describes the window as text, and passes on what the agent wants to say to you.

| Tool | |
| --- | --- |
| `start` | Open an app on a screen of its own and read it, or get an empty screen |
| `inspect`, `read` | Read the window as text, or one long item in full |
| `set`, `press` | Fill in fields, or press one control |
| `ask` | Nudge you |
| `snapshot` | Take a picture of the window |
| `status`, `finish` | Check on a Space, or hand the window back |

Agents that have their own tools for clicking and typing can use those instead. The same tools work in a terminal:

```console
$ export PATH="$HOME/Applications/alcove.app/Contents/MacOS:$PATH" ALCOVE_CLIENT=checkout
$ alcove start Checkout "Check the empty form" --app Safari
space: Checkout
state: working
…
heading "Checkout"
text field "Full name" [1.4 set]
text field "Email" [1.5 set]
button "Continue" [1.6]

$ alcove set 1.4="Ada Lovelace" 1.5="ada@example"
$ alcove press 1.6
$ alcove finish "The email message appears"
```

The numbers in brackets are how the agent points at things. Run `alcove --help` for everything.

## Safety

An agent in alcove works as you, in your real apps. These are the things that keep that in check.

| | |
| --- | --- |
| **You can see and stop everything** | The notch says when an agent starts. Stop ends it at once, and it needs a click from you to come back. |
| **Only the window it was lent** | Through alcove, an agent can only read and change that window, never alcove itself. It does see the names of your open apps and of that app's other windows, so it can ask for the right one. alcove does not use your mouse or keyboard. |
| **The window you are using is left alone** | If an agent asks for it, alcove waits until you switch to another app, or have been away from your Mac for five minutes. |
| **You see what you approve** | Hidden characters are removed or marked, and Approve stays off until you have scrolled to the end. |
| **Nothing goes online** | alcove has no account, no tracking and no server. It only contacts GitHub, to look for updates. Agents reach it through a private file on your Mac that other users cannot open. |
| **Updates have to be genuine** | The installer and the app both refuse any download that is not signed with alcove's own certificate. macOS stops other programs from loading code into it. |

What alcove **cannot** protect you from:

- **It is not a sandbox.** The window keeps your account and logins. Any program already running as you on this Mac can start a Space, so use agents you trust.
- **A web page can try to trick an agent.** alcove tells agents to treat what is in a window as information, not instructions, but the agent decides what to believe. For anything that matters, turn on **Ask Me Before Agents Change Anything**.
- **An agent's own tools are not alcove's.** Pause and approvals hold back what an agent does through alcove. If it has other tools for clicking and typing, those go their own way.
- **A change that is already on its way cannot be called back.** Pause and Stop hold back everything after it.
- **Programs in a terminal that share an `ALCOVE_CLIENT` name share their Spaces.** Give each its own name.
- **Apple has not checked it.** Releases are signed, but not yet notarised by Apple.

## Good to know

- **Some apps can't be driven.** alcove uses the controls an app offers to Accessibility. A few offer none.
- **It is experimental.** The extra screen depends on private macOS interfaces, which an update could break.
- **An agent can open alcove.** That is how it starts by itself, so quitting alcove does not keep an agent out. **■** does.
- **The live picture only runs while you look at it.** With no preview open, alcove records nothing for you.

## Build from source

```sh
git clone https://github.com/abduljamac/alcove.git
cd alcove
make install   # build and install to ~/Applications
make test
```

Needs a Swift 5.10 toolchain. There are no third-party dependencies. A copy you built yourself does not update itself.

[MIT licence](LICENSE)
