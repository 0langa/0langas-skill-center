---
name: claude-desktop-instances
description: Create, label and manage several Claude Desktop app instances on Windows so different accounts can run side by side, each with its own data folder, badged icon and Desktop/Start menu shortcut. Use this whenever the user wants a second (or third) Claude desktop app, wants two Claude accounts open at the same time, asks for separate work/personal/client Claude windows, wants to rename, re-badge, recolor, relabel, list, launch or remove such instances, is confused about which account is in which window, or asks for an "isolated" Claude instance with its own plugins, skills, settings or local MCP servers, even if they never use the word "instance".
when_to_use: When the user wants more than one Claude Desktop app on Windows, wants two Claude accounts open at once, or wants to create, relabel, re-badge, list, launch, isolate or remove such instances.
type: prompt
whenToUse: When the user wants more than one Claude Desktop app on Windows, wants two Claude accounts open at once, or wants to create, relabel, re-badge, list, launch, isolate or remove such instances.
disableModelInvocation: false
---

# Claude Desktop instances (Windows)

## How this works

Claude Desktop runs once per data folder. Installing a second copy (the Microsoft Store one next to the installer one) does not give a second app: both copies use the same data folder, so the second launch just focuses the first window.

Starting the app with `--user-data-dir=<folder>` gives a truly separate instance with its own sign-in, chat cache, desktop settings and local MCP servers. The switch is honoured by the app but is not a documented feature, so say once that an app update could break it.

`scripts/claude-instances.ps1` does the mechanical work: it keeps a registry of instances in `%USERPROFILE%\.claude-desktop-instances\instances.json`, draws a badged icon per instance, and creates the shortcuts. Use it rather than hand-building shortcuts; it encodes several things that went wrong when this was first done by hand.

## Running the script

| Command | What it does |
|---|---|
| `detect` | Installed Claude copies, running instances, whether this shell is sandboxed |
| `list` (`-Json`) | Registered instances with status, plus unregistered instances and shortcuts it found |
| `create -Id <slug> -Label <text>` | New instance. Options: `-Default`, `-DataDir`, `-ShortcutName`, `-Badge`, `-Color`, `-App`, `-Isolated on`, `-SeedCode`, `-CopyMcpFrom`, `-Desktop off`, `-StartMenu off`, `-Notes`, `-Launch` |
| `edit -Id <slug>` | Change `-Label`, `-ShortcutName`, `-Badge`, `-Color`, `-Notes`, `-Desktop on\|off`, `-StartMenu on\|off`, `-Isolated on\|off` |
| `remove -Id <slug>` | Drop shortcuts, icon and registry entry. `-DeleteData` also removes the data folder (Recycle Bin; add `-Permanent` to skip it) |
| `launch -Id <slug>` | Start an instance |

Colors: black, gray, blue, green, red, purple, pink, teal, orange, yellow, white, or `#RRGGBB`. Badges are one or two characters.

**Where to run it.** Shells started by the Claude desktop app have their AppData writes silently redirected into the app's private package folder. A Start menu shortcut written from such a shell exists only inside that private folder and never appears for the user. The script checks for this and refuses to change anything (it prints `SANDBOXED` and exits with code 20).

- `detect`, `list` and `help` are read-only and run fine from any shell.
- `create`, `edit` and `remove` have to run in the user's own shell. In the desktop app, use the Terminal panel tool (`run_in_terminal`) and then read the tab's output. That tool takes one literal command line, with no variables or pipes, so spell everything out and single-quote the values:

  ```
  & '<skill folder>\scripts\claude-instances.ps1' create -Id work -Label 'Work account' -Badge W -Color blue -Launch
  ```

- With no terminal tool, give the user that command to paste into PowerShell.

Do not try to get around a `SANDBOXED` refusal; the result would look successful and be invisible.

If PowerShell refuses to run the script because of its execution policy, tell the user and let them choose; the one-off form is `powershell -ExecutionPolicy Bypass -File '<path>' <args>`.

## Guided flow: a new instance

1. **Look first.** Run `detect` and `list`. Show the user what exists in a line or two. If `list` reports unregistered instances or shortcuts (set up by hand earlier), offer to register them so they can be managed too: `create -Default ...` for the normal data folder, `create -DataDir '<existing folder>' ...` for another one. An existing data folder keeps its sign-in.

2. **Ask what only the user knows**, in one batch (use the question tool if there is one):
   - *What is this instance for, and which account will be signed in there?* This becomes the label.
   - *Badge and color.* Say which badges and colors are already taken so the new one is distinct.
   - *Shortcut name and location.* Suggest `Claude <badge> (<label>)`, on the Desktop and in the Start menu.
   - *How separate should it be?* Offer the plain default; explain the other levels only if they ask for isolation (next section).
   - *Carry over local MCP servers?* Only worth asking if an existing instance has some.

3. **Read the plan back** in a short summary and get a yes before creating anything.

4. **Create it** with `-Launch`. The window that opens shows the sign-in screen; the user signs in there. Never type credentials for them.

5. **Confirm who is where.** After they sign in, ask them to check that the account shown in the new window matches the label. If not, fix it with `edit`.

6. Mention that the plain "Claude" entries in the Start menu belong to the installed apps, cannot be renamed, and always open the default instance.

### Never guess which account is in which window

Claude cannot see which account is signed in to any window, including the one it is running in. The first time this was done by hand, the already-open window was assumed to be the "main" account; it was the second one, and every shortcut had to be relabelled. Ask, and confirm again after sign-in.

`edit` changes label, shortcut name, badge and color without touching the data folder or the sign-in, so relabelling is cheap. Shortcut names must be unique: to swap the names of two instances, move one to a temporary name first.

## How separate is an instance?

Every instance, by default, has its own:

- sign-in and therefore its own claude.ai account, chats and projects
- desktop app settings, local MCP servers (`claude_desktop_config.json`) and desktop extensions
- locally stored session data inside its data folder

Every instance on the same Windows user shares:

- the Claude Code setup in `%USERPROFILE%\.claude` (plugins, skills, `settings.json`, `CLAUDE.md`, Code history)
- the `%USERPROFILE%\Claude` files folder

Two further levels exist. Find out which one the user means before promising anything; "isolated" is ambiguous.

**Own Code setup (`-Isolated on`).** The instance gets its own Claude Code config folder, so plugins, skills, settings and memory in its Code tab are separate from the others. It starts empty, which means this skill and every other personal skill are missing there unless copied: `-SeedCode skills,settings,memory` copies those from the normal setup. Plugins are not copied; install them inside the instance. This only applies when the instance is started from its shortcut or `launch`. It is expected to work from how the app builds the session environment, but verify it: after the first Code session in that instance, `list` should show its Code setup as "in use". If it still says "not used yet", say so plainly and see `references/isolation.md` for the fallback.

**No claude.ai account at all.** A signed-in instance always syncs with its claude.ai account; that cannot be switched off per instance. The only way to run without claude.ai is the app's third-party inference mode, which needs the user's own model provider (API key, gateway, Bedrock and so on), is billed separately, and is configured inside the app. The script does not automate it and Claude must not enter API keys. Details and limits are in `references/isolation.md`; read it before discussing this option.

## Connectors, plugins and MCP servers

- **claude.ai connectors** belong to the account. They appear after sign-in; there is nothing to copy.
- **Local MCP servers** are per data folder. `-CopyMcpFrom <id|default>` copies them from another instance at creation. To change them later, edit `claude_desktop_config.json` in the instance's data folder while that instance is closed. Server entries can contain secrets in `env`; they are copied as they are and stay on this machine.
- **Desktop extensions** are installed inside each instance.
- **Claude Code plugins and skills** are shared through `%USERPROFILE%\.claude` unless the instance has its own Code setup.

## Managing existing instances

- **List:** `list` shows label, badge, data folder, shortcuts and whether each instance is running.
- **Edit:** see the table above. A badge or color change writes a new icon file, so Windows picks it up immediately.
- **Remove:** `remove -Id <slug>` keeps the data folder, so the instance can be registered again later without signing in again.
- **Remove with data:** `-DeleteData` sends the data folder to the Recycle Bin. Before running it, tell the user the exact folder and what goes with it (the sign-in and anything stored only locally, such as Code and Cowork session history in that folder; chats on claude.ai are not affected) and get an explicit yes. Use `-Permanent` only if they ask for it. The default data folder is never deleted.
- An instance must be closed before its data is deleted. Ask the user to quit it (tray icon, Quit) rather than ending the process, since it may hold unsaved work.

## Limits worth mentioning when relevant

- Windows only, and only the packaged app (installer or Microsoft Store copy). An old-style install is detected but not managed.
- `claude://` links, the Claude in Chrome connection and "start at login" are not per instance; expect them to follow the default instance.
- Several instances of the same copy run side by side (three at once were tested). Cowork running in two instances at the same time is untested.
- Keep extra data folders outside AppData; the script enforces this because the packaged app treats AppData specially.
