# Isolation levels: what is known and how sure

Read this before promising the user any kind of "isolated" instance. Each claim is marked with how it was established, because app updates can change any of it.

- **Tested** means it was run and observed on a real machine (Claude Desktop 19.39161.4, Windows 11, December 2026).
- **From the app** means it was read out of the app's own code or text, not exercised end to end.
- **From the docs** means Anthropic's documentation says so.

## Level 1: separate data folder (the default)

- `--user-data-dir=<folder>` gives a separate instance with its own sign-in. **Tested.**
- Without that switch, the installer copy and the Store copy share one data folder (`%APPDATA%\Claude`), so the second launch only focuses the first window. **Tested.**
- Several instances can run from the same installed copy, each with its own folder. **Tested** with three at once.
- The environment variable `CLAUDE_USER_DATA_DIR` does not work: release builds log that they ignore it. **From the app.**
- `claude_desktop_config.json` (local MCP servers, desktop preferences) lives in the data folder, so it is per instance. **Tested** that the file is created there.
- Data folders under AppData are unreliable for the packaged app, which redirects or special-cases AppData paths. Keep them elsewhere, for example under `%USERPROFILE%\.claude-desktop-instances\profiles`. **Tested** that shells started by the app get their AppData writes redirected.

## Level 2: own Claude Code setup

What it is: the instance's Code tab reads plugins, skills, `settings.json` and `CLAUDE.md` from its own folder instead of `%USERPROFILE%\.claude`.

How the script does it: a shortcut cannot set an environment variable, so the shortcut starts a small launcher (`launchers\<id>.cmd`) that sets `CLAUDE_CONFIG_DIR` and then starts the app. The shortcut runs it minimised.

How sure:

- The app builds the environment for Code sessions by copying its own process environment and then applying the user's configured variables on top. **From the app.** So a variable set before the app starts should reach the sessions.
- `CLAUDE_CONFIG_DIR` is the standard Claude Code setting for the config folder. **From the docs.**
- The whole chain was not exercised, because that needs a signed-in instance. **Not tested.**

How to check: start a Code session in that instance, then run `list`. "in use" means files appeared in the folder. If it still says "not used yet":

1. Make sure the instance was started from its shortcut or `launch`, not from the plain Start menu entry.
2. Fallback: the app has its own setting for Code environment variables (its text refers to setting `CLAUDE_CONFIG_DIR` "in Desktop Settings"). The user can set `CLAUDE_CONFIG_DIR` there to the folder shown by `list`. That setting is stored encrypted in the instance's data folder, so the script cannot write it.

Consequences to tell the user:

- The folder starts empty. Personal skills, plugins, settings and memory are missing until copied (`-SeedCode skills,settings,memory`) or installed again.
- Plugins are not copied because their install records contain absolute paths back to the original folder; copying them would leave the two setups entangled.
- Code session history made in that instance lives in its own folder and is not visible from the others.

## Level 3: no claude.ai account (third-party inference mode)

What it is: the same desktop app, with model calls going to a provider the user supplies instead of claude.ai. Chats are stored locally and not synced to claude.ai. No Claude account is needed. **From the docs.**

What it needs: a model provider and its credentials. The documented provider types are a gateway, the Claude API, Claude Platform on AWS, Amazon Bedrock, Google Cloud, and Microsoft Foundry. Usage is billed by that provider, separately from any Claude subscription. **From the docs.**

How it is set up on one machine: in the app, Help > Troubleshooting > Enable Developer Mode, then Developer > Configure Third-Party Inference, then Apply and restart. Organisations can also set it through registry policy under `HKCU\SOFTWARE\Policies\Claude` or `HKLM\SOFTWARE\Policies\Claude`. **From the docs.** Unless the login-screen chooser is disabled by policy, the sign-in screen then offers both the provider and claude.ai. **From the app.**

Where its data goes: `%LOCALAPPDATA%\Claude-3p`, separate from the normal data folder. **From the docs.** Claude Code's `%USERPROFILE%\.claude` and the `%USERPROFILE%\Claude` folder are still shared with normal mode. **From the docs.**

What is not known:

- Whether third-party mode respects `--user-data-dir`, and so whether there can be more than one such instance. **Not tested.**
- Whether a third-party instance and signed-in instances run comfortably at the same time. **Not tested.**

What Claude should do: explain the above, point to the docs, and let the user do the provider setup themselves in the app. Do not enter API keys or other credentials for them, and do not write policy registry keys unless they explicitly ask for that.

Docs: `https://claude.com/docs/third-party/claude-desktop/overview.md` (installation, configuration and data-storage pages sit beside it).

## What cannot be isolated

- A signed-in instance always syncs with its claude.ai account. There is no per-instance switch for that.
- claude.ai connectors belong to the account, not the instance.
- `claude://` links, the Claude in Chrome native-messaging registration and the "start at login" task are registered once per installed copy, not per data folder. **From the app** (package manifest).
- Both installed copies write logs to the same folder, `%LOCALAPPDATA%\Claude\logs`; instances with their own data folder also keep a `logs` folder inside it. **Tested.**
