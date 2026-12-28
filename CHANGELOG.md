# Changelog

## 0.2.0

The first public release. Give an AI agent one of your windows on a virtual screen, and watch and approve its work from the notch.

**New in the notch**

- Point at the notch to look inside, or press ⌥Space to keep it open. It hides behind the camera when nothing is running.
- Pick a window, approve changes, answer questions, pause and stop without leaving what you are doing.
- Long requests scroll, and Approve appears once you reach the end.
- Alcove no longer sits in the Dock. Its window is there for extra options, history and permissions.

**Easier for agents**

- Nine tools instead of twelve. Calls wait for your decision, and every reply says what to do next.
- Several fields can be filled in under one approval. Pressing a button always asks separately.

**Good to know**

- Needs macOS 14 or later, on Apple silicon or Intel. The camera tab needs a MacBook with a notch. Other screens get a small tab at the top while an agent is working.
- Alcove is experimental. It uses private macOS interfaces, and it does not isolate the agent from your account.
- The app is not notarised by Apple yet, so macOS may ask for your permissions again after an update.
- If you used 0.1.0 with an agent, restart the agent. `attach`, `list` and `pause` have gone: use `start` with the name of a running Space, and `status`.
