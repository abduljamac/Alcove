# Changelog

## 0.4.1

Notch and UI animations are now smooth at 120Hz, including when rapidly toggling with ⌥Space.

- The notch now opens, closes, and reverses mid-flight with a display-linked spring and GPU mask instead of fixed-duration snapshots.
- Closing the notch hands the keyboard back without stalling, and opening no longer blocks on permission checks, icon decoding, or outside-click monitor setup.
- Button presses, selection highlights, status dots, and picture-in-picture transitions animate smoothly and respect Reduce Motion.

## 0.4.0

alcove now lives entirely in the notch. The window is gone, and so is the Dock icon that came with it.

- What has ended is a list in the notch, with what came of each beside it. **×** removes one and **Clear all** removes the rest. Press ⌥Space, or click the clock while an agent is working.
- When the Space you are watching finishes, the notch stays open and shows the result.
- Permissions are asked for in the notch, one at a time. It gets out of the way of System Settings and comes back for the next one. The live picture is offered once, and **Not now** is fine.
- **Skip** tells an agent that you are not answering its question.
- If a window cannot be moved back, the notch offers **Try again** and **Disconnect**.
- The menu bar icon shows when alcove needs something from you. Its menu is shorter: only what you can do now, with the rest under **Settings**.

**Gone with the window**

- The activity log, all pictures side by side, and **Disconnect agent**. Use **Take control** or **■**.
- The name, task, size, scale and time limits of a Space you start yourself. It is named after its app and fits its window. A Space still ends once its agent has been idle for two hours.
- Asking first, and pictures, for one Space only. The menu has both for every agent.

**Fixed**

- **Ask Me Before Agents Change Anything** and **Let Agents Take Pictures** now work in both directions. Agents already at work kept the stricter choice after you had changed it back.
- A click in the notch or in picture in picture is no longer lost when it redraws while the button is down.

## 0.3.1

The alcove window is simpler. It shows what is running, then what has ended.

- What has ended takes one line, with what came of it. **×** removes it, and **Clear all** removes everything that has ended.
- Stop a Space from its picture. The first click asks **Stop?**, the second gives the window back.
- A Space that needs you comes first, and you reply or review on its picture.
- A Space you stop before any agent has worked in it is no longer listed.
- Search, filters, the row of labels and the bar at the bottom are gone. Each state is said once.
- Missing permissions are always shown, not only when the list is empty.

**Fixed**

- A click is no longer lost when the window redraws while the button is down.
- On a busy Mac, a click made before the notch has finished drawing no longer counts as **Approve** or **Start**.
- Pressing Return no longer reopens a Space you removed.
- Closing the screen of finished work no longer replaces its result with “Space stopped”.
- The activity list stays where you scrolled to while the agent works.
- The page of a Space that has ended no longer has a button that opens a different one, or says your desktop is being kept free.

## 0.3.0

Agents start by themselves, alcove keeps itself up to date, and the name is now all lowercase.

**Agents start by themselves**

- Ask an agent to do something in an app and it gets a screen without you picking a window or pressing Start. alcove and the app open if they are closed.
- The screen fits the window, and alcove keeps asking until the app has noticed its new screen. Starting no longer fails with “The window is closed, minimised or outside its Space”.
- Agents no longer ask before each change, and they can take pictures of the window. Both are in Options. You are nudged when something is wrong or the agent needs guidance.
- Press Start on a window yourself and any agent that looks for work finds it there, and can begin without another click.
- An agent can ask for an empty screen, and is told where its screen and window are, so it can use tools of its own.
- When an agent closes or crashes, its windows come back straight away.
- After you stop an agent or turn one away, it needs one click from you before it can start again, even if alcove was closed in between.
- If the only window is the one you are using, alcove leaves it alone, tells you, and carries on when you switch to another app or have been away for five minutes.

**Updates itself**

- alcove finds new versions, checks them and installs them when no Space is in use. You no longer need to delete and reinstall it. It never restarts while an agent is working, or within an hour of one finishing.
- **Check for Updates…** in the menu looks straight away.
- Moving to this version is the last manual install, and macOS asks for Accessibility and Screen Recording once more.

**Safer**

- **Ask Me Before Agents Change Anything** and **Let Agents Take Pictures** are now in the menu, and apply to every agent.
- Other programs can no longer load their code into alcove and borrow its permissions.
- An agent cannot ask for alcove's own window, or drop the choices you made for a Space by finishing and starting again.
- For an hour after you stop an agent or turn one away, agents alcove has not met also need a click from you.
- Hidden and misleading characters are removed from what agents and windows show you, or marked when you are asked to approve them, and Approve stays off until you have scrolled to the end.
- Pausing, stopping, disconnecting or taking control stops an agent halfway through a list of changes. **Pause all agents** also holds back agents that are still starting.
- The app and the installer refuse any download that is not signed with alcove's certificate.
- Agents reach alcove through a private folder in your home folder. Restart agents that were open before you installed this version.

**Fixed**

- A failed edit or press is now reported to the agent as an error.
- Text you change while an agent is working is no longer overwritten when it happens to be the same length.
- Lending the window you are typing in no longer leaves your keyboard in it.
- A sandboxed program is told it is not allowed to reach alcove, instead of that alcove is not running.
- Long lists show what is on screen, and no longer hide the rest of the window.
- You can pause or take control while an agent waits for an answer.
- Two agents that ask for the same app at the same moment no longer get the same window.
- An install that fails or is interrupted puts the old copy back.
- alcove checks that a window came back to its old size and place, and says so.

## 0.2.0

The first public release. Give an AI agent one of your windows on a virtual screen, and watch and approve its work from the notch.

**New in the notch**

- Point at the notch to look inside, or press ⌥Space to keep it open. It hides behind the camera when nothing is running.
- Pick a window, approve changes, answer questions, pause and stop without leaving what you are doing.
- Long requests scroll, and Approve appears once you reach the end.
- alcove no longer sits in the Dock. Its window is there for extra options, history and permissions.

**Easier for agents**

- Nine tools instead of twelve. Calls wait for your decision, and every reply says what to do next.
- Several fields can be filled in under one approval. Pressing a button always asks separately.

**Good to know**

- Needs macOS 14 or later, on Apple silicon or Intel. The camera tab needs a MacBook with a notch. Other screens get a small tab at the top while an agent is working.
- alcove is experimental. It uses private macOS interfaces, and it does not isolate the agent from your account.
- The app is not notarised by Apple yet, so macOS may ask for your permissions again after an update.
- If you used 0.1.0 with an agent, restart the agent. `attach`, `list` and `pause` have gone: use `start` with the name of a running Space, and `status`.
