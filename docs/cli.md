# `limit-lifeboat` command line and JSON schema

`limit-lifeboat` ships inside the app (`Contents/Helpers`). Settings →
Command Line & Status Line links it into `~/.local/bin`.

| Command | Reads | Needs the app running |
| --- | --- | --- |
| `status`, `list`, `active` | the app's store | no |
| `history [--days N]` | the app's store | no |
| `sessions` | the process table and Claude Code transcripts | no |
| `statusline` | the store, plus Claude Code's stdin | no |
| `preflight` | the process table and system memory | no |
| `refresh [account-id]` | asks the app | **yes** |
| `switch <account-id>` | asks the app | **yes** |
| `switch-pi <account-id>` | asks the app to switch Pi only | **yes** |

The read commands never contact Anthropic or OpenAI and never write anything.
`refresh`, `switch` and `switch-pi` ask the running app to do the work over its control
socket (see [Control socket](#control-socket)). The CLI itself never reads or
writes a credential. Capture, rename and remove are only available in the app.

## Exit codes

| Code | Meaning |
| --- | --- |
| 0 | Success |
| 1 | Usage error (unknown command or option, bad id, `--days` out of range) |
| 2 | The store could not be read |
| 3 | `preflight`: memory is critically low |
| 4 | `refresh`/`switch`/`switch-pi`: the app is not running (`app_not_running`) |
| 5 | `refresh`/`switch`/`switch-pi`: the app could not do it (see `error.code`) |

## Schema versions

Every `--json` document carries `schema`. The current version is **2**.

- **Schema 1** covered `status`, `list` and `active`.
- **Schema 2** only adds things. It adds `issues` and `app` to those three
  (with `--detail`), and the `history`, `sessions`, `refresh`, `switch` and `switch-pi`
  documents. No schema 1 field was renamed, removed or given a new meaning.

**Upgrading from 1.1.x:** since Limit Lifeboat 1.2.0 the default `--json`
output is `"schema": 2`. Without `--detail`, `status`, `list` and `active`
print exactly the schema 1 keys, so a consumer that ignores unknown keys keeps
working unchanged. A consumer that checks for `schema == 1` must pass
`--schema 1`, which prints the exact schema 1 document (no `issues`, no `app`,
`"schema": 1`).
`limit-lifeboat version --json` prints
`{"version": "…", "schema": 2, "supportedSchemas": [1, 2]}`.

Dates are ISO 8601 in UTC (`2026-10-18T13:38:41Z`). Fields marked *optional*
are omitted when there is no value. They are never `null`.

## `status`, `list`, `active`

`list` is `status` without readings. `active` is `status` filtered to
`isActive` accounts. `--detail` adds the fields marked *v2, --detail*.

```jsonc
{
  "schema": 2,
  "generatedAt": "2026-10-18T14:00:00Z",
  "app": {                          // v2, --detail
    "running": true,                // the control socket answered just now
    "issuesUpdatedAt": "…",         // optional, last change to account-issues.json
    "pi": {                         // optional, running app with locally linked Pi accounts
      "accountIds": ["37B6ABE1-…"], // saved Codex profile IDs
      "activeAccountId": "37B6ABE1-…", // omitted if the current Pi login is unknown
      "followsCodex": false
    }
  },
  "accounts": [
    {
      "id": "37B6ABE1-…",           // stable account id (UUID); use it for refresh/switch
      "provider": "claude",         // "claude" | "codex"
      "label": "Work",
      "email": "…",                 // optional
      "organization": "…",          // optional
      "plan": "Max 20x",            // optional
      "isActive": true,             // the provider CLI is logged into this account
      "priority": 0,                // rank within its provider, 0 = first choice
      "reading": {                  // optional; absent when never read (and always for `list`)
        "risk": "healthy",          // healthy | warning | depleted | stale | unknown
        "mostConstrainedPercent": 67,   // optional; max usedPercent across windows
        "windows": [
          {
            "id": "weekly-all",
            "kind": "weekly",       // session | weekly | weeklyScoped | …
            "label": "Weekly (all models)",
            "usedPercent": 67,
            "risk": "healthy",
            "resetsAt": "…"         // optional
          }
        ],
        "lastRefreshed": "…",
        "ageSeconds": 120,          // check before trusting the numbers
        "source": "Anthropic usage API",
        "extraUsage": "…"           // optional; formatted overage spend
      },
      "issues": [                   // v2, --detail; [] when nothing is wrong; most severe first
        {
          "code": "needs_login",
          "severity": "error",      // info | warning | error
          "message": "…",           // user-facing; never contains credentials
          "source": "app",          // app = the app's last refresh state; store = derived by the CLI
          "since": "…",             // optional; when the app first saw this code
          "retryAt": "…"            // optional; when the app retries on its own
        }
      ]
    }
  ]
}
```

### Issue codes

| Code | Severity | Source | Meaning |
| --- | --- | --- | --- |
| `read_failed` | warning | app | A usage read failed. The last reading is kept and retried. |
| `rate_limited` | info | app | The provider is throttling usage requests. Heals on its own. |
| `rotation_deferred` | warning | app | Renewing the login was postponed. A refresh may continue it. |
| `usage_paused` | info | app | The access token expired while idle. A refresh renews it. |
| `switch_required` | warning | app | Shares the active login's token chain. Switch to it to renew. |
| `credential_repair_required` | error | app | A refreshed login was not saved everywhere. A refresh repairs it. |
| `provider_access_forbidden` | error | app | The provider denied the usage endpoint for this login. |
| `authorization_required` | error | app | macOS Keychain access must be granted in the app. |
| `credential_access_blocked` | error | app | Credential access is blocked (for example, a replaced build). |
| `keychain_locked` | error | app | The Keychain is locked or access was denied. |
| `needs_login` | error | app | The saved login can't be recovered. Log in again. |
| `no_reading` | info | store | No usage has been recorded for this account yet. |
| `stale_reading` | warning | store | The last reading is over 30 minutes old. |

App-sourced issues come from `account-issues.json`, which the app rewrites
whenever an account's refresh state changes. While `app.running` is false,
they are as of `app.issuesUpdatedAt`.

## View usage on another Mac

1. Open the menu and choose **Mac usage**. The button appears when bb is
   installed in `~/.local/bin`, `/opt/homebrew/bin` or `/usr/local/bin`.
2. If the Mac belongs to a remote bb server, select its existing enrollment
   under **bb connection**. The menu lists local bb machine folders in
   `~/.bb-machines`. Only the bb command uses this selection.
3. Select the source Mac. Keep Limit Lifeboat running there and enable the
   Lifeboat plugin in bb. The menu now shows that Mac's Claude and Codex
   memberships. **CLI default** is the login for new sessions on that Mac.
   A running session may still use an earlier login.

The menu bar marks remote limits **REMOTE**. On a display with a notch, a long
title shortens to the limit with the least remaining quota per provider, or
just **REMOTE** where space is tight. With a Mac pinned, the local title
also adapts to fit and can shrink to the lifebuoy alone. Hover over the menu
item or open it for the full list. Lifeboat remembers the source across
launches. Choose **This Mac** to return to local accounts, stop remote
checks and access local settings and sign-in actions. Opening a local
notification also returns to local accounts. The local app's regular background
work continues independently. A connection failure clears the remote numbers
and keeps the source visible.

If the bb connection is available only inside a bb terminal, open one on
the Mac where you want the window to appear. From a checkout with the
Xcode Command Line Tools installed, run
[`apps/macos/scripts/open-mac-usage.sh`](../apps/macos/scripts/open-mac-usage.sh).
An optional machine ID from `bb machine list --json` preselects the source.
This opens a standalone viewer without starting another menu app.

The menu and standalone viewer list Macs through bb and run
`bb lifeboat status --host <id> --json` on selection and once a minute
while the source is selected, including when the popover is closed.
⌘R rereads the saved report. Provider refreshes stay on the source Mac.
Remote account details stay in memory. The remote view has no controls
for changing the selected Mac's sign-in or switching its accounts.
Two memberships with the same address stay separate.

### Open a local shortcut for a remote membership

In the main menu, **Open locally** opens a Terminal shortcut on the Mac
in front of you. **Open thread** continues the existing session on the
selected Mac. The percentages in the remote view always come from that Mac.

To show **Open locally**, pin a local `.command` file for a Claude membership.
Use a file you have reviewed and trust. Terminal runs it with your permissions.
Keep secrets out of the file. For example, a shortcut can enter a local
project and launch the official Claude Code CLI with its own local sign-in.
The shortcut receives no arguments, account data or login from the other Mac.

1. Find the Mac ID with `bb machine list --json` and the membership's `id`
   with `bb lifeboat status --host <host_id> --json`. Use the membership ID
   even if two memberships share an email.
2. On the viewing Mac, from a checkout, run
   [`apps/macos/scripts/pin-local-shortcut.sh`](../apps/macos/scripts/pin-local-shortcut.sh)
   with `<host_id> <account_uuid> /path/to/your.command`.
3. Reopen **Mac usage**. Select **Open locally** on the matching row and
   check the membership in Terminal. Lifeboat cannot verify which login
   the shortcut uses. Pin the shortcut on each Mac where you want it.

The helper copies the shortcut to
`~/Library/Application Support/LimitLifeboat/Local Shortcuts/<host_id>/<ACCOUNT_UUID>.command`
and pins its SHA-256 digest in local app preferences. The file and both
shortcut directories must be owned by you with mode `0700`. Edits to the
installed file disable the button until you review it and pin that file
again. To unlink, run the same helper with `--unlink` in place of the path.
The file remains on disk. The standalone viewer does not launch shortcuts.

### Continue a live Claude Code session

1. Start Claude in a **thread terminal** in bb on the Mac with the project
   and working login. Leave the terminal running and the Mac online.
2. From another Mac connected to the same bb account, open the same thread
   and press **⌘⇧Enter** (the default terminal shortcut). Select the existing
   terminal by name. The working directory, files and login stay on the
   first Mac. You share one prompt, so type on one Mac at a time.
3. Optionally, in **Mac usage**, select the host Mac, choose **Link a running
   bb terminal…** and paste its ID from `bb terminal list --thread <thread-id> --json`.
   The standalone script also accepts `<host-id> --session <terminal-id>`.

**Open thread** checks the terminal again before asking bb to navigate.
This can change the focused thread in **all connected bb windows**. Use
**Copy reference** if you prefer to navigate yourself. You still select
the terminal in bb. The shortcut never sends keystrokes, reads terminal
output or starts a process in that thread. The menu stores the selected
connection name, Mac ID and display mode. Each shortcut stores the Mac,
thread, terminal and (for a pair) environment IDs and terminal start times.
The standalone viewer and menu keep separate preferences.
**Unlink** removes the local shortcut and leaves the terminals
running. Without a standby, link a new terminal explicitly after an exit.

You can also use Anthropic’s
[Remote Control](https://code.claude.com/docs/en/remote-control) with the
same account and organization. For projects running locally, use Claude’s
[own sign-in for each account](https://code.claude.com/docs/en/authentication#log-in-with-multiple-accounts).
The viewer never transfers [Claude session credentials](https://code.claude.com/docs/en/legal-and-compliance#authentication-and-credential-use).

### Reconnect automatically after Claude exits

The optional [standby helper](../apps/macos/scripts/claude_standby.py) runs
on the project Mac. It needs bb, the macOS Command Line Tools and a Claude
Code CLI with `agents --json` and [resume by session ID](https://code.claude.com/docs/en/cli-reference).

1. Start a named, interactive Claude session in a bb thread terminal.
   For example, use `claude --name "Project notes"`. Pick a unique name.
2. In a **second terminal in the same bb thread and directory**, run
   `/path/to/claude_standby.py --after <original-terminal-id> --name "Project notes"`.
   Wait for **Standby ready**. Keep using the first terminal.
3. While both terminals are running, link their IDs in **Mac usage** on each
   viewing Mac. Unlink an existing single shortcut first, or run
   `lifeboat-macs <host-id> --session <original-id> --standby <standby-id>`
   in a connected bb terminal. The viewer checks the pair every 15 seconds
   and immediately before **Open thread**.

When the original process and terminal end, the helper checks for competing
sessions and reopens the same conversation in its own terminal. Select that
terminal in bb with **⌘⇧Enter**. A never-saved session reopens as an empty
prompt with the same ID. If previously detected history disappears, the helper
stops. It never reads message text, selects the most recent chat, approves
permissions or submits a prompt. Claude uses the host’s current local login.

This is a foreground terminal, with no login item. Keep the project Mac
online. Closing the standby terminal or restarting the host stops automatic
reconnection. Press **Ctrl-C** while waiting or during the five-second
countdown after a later exit to stop. A rapid exit within 30 seconds of
relaunch stops retries. To set up another standby, repeat the steps above.

### Sign in for local files

For a project on the laptop, choose **Log In** or **Renew** on the saved
Claude account in Limit Lifeboat. With a known address and a compatible
Claude Code CLI, Lifeboat prefills the email in Claude’s official login.
If the address has multiple memberships, check the plan and organization
before approving. The address is a hint. The app still checks the identity
returned by the CLI. To renew an inactive account and keep the current
default, use **… → Log In via Terminal** when available.

An optional, standalone Terminal shortcut works with the signed app in
`/Applications` and Claude Code in `~/.local/bin`, `/opt/homebrew/bin` or
`/usr/local/bin`. Build it from the repository root with Xcode Command Line Tools.

```sh
mkdir -p "$HOME/.local/bin"
swiftc -parse-as-library -target "$(uname -m)-apple-macos14.0" \
  apps/macos/Sources/LimitLifeboat/{DistributionIdentity,LocalClaudeLogin}.swift \
  apps/macos/scripts/ClaudeLoginMain.swift -o "$HOME/.local/bin/lifeboat-login"
```

- `lifeboat-login --list` shows this Mac’s saved Claude memberships and last
  reported sign-in issues. It reads the installed CLI’s local list only.
- Run `lifeboat-login` in a local terminal and choose a number. Return cancels.
  Completing Claude’s browser login sets that account as the local default
  for new sessions. The running app detects the login on its next refresh.
  The shortcut has no remote mode and cannot renew an inactive account
  without changing the default.

## `history --json [--days N]`

Saved-account usage history. `N` is 1 to 30, default 7. The app keeps 30 days.
The app records a reading only when a window's numbers change, so gaps between
records are not missing data.

```jsonc
{
  "schema": 2,
  "generatedAt": "…",
  "days": 7,
  "since": "…",                     // generatedAt - days
  "accounts": [                     // every saved account, status order
    {
      "id": "…", "provider": "claude", "label": "Work",
      "records": [                  // oldest first; [] when none in the window
        {
          "timestamp": "…",
          "windows": [
            {
              "id": "session", "kind": "session", "label": "Session (5h)",
              "usedPercent": 36,
              "resetsAt": "…",      // optional
              "windowMinutes": 300  // optional
            }
          ]
        }
      ]
    }
  ]
}
```

## `sessions --json`

The running Claude Code and Codex sessions, found the same way the app's
Sessions view finds them.

```jsonc
{
  "schema": 2,
  "generatedAt": "…",
  "providers": [                    // always both, claude then codex
    {
      "provider": "claude",
      "count": 2,
      "memoryBytes": 812345678,     // every session, including the tools/servers each started
      "sessions": [                 // oldest first
        {
          "pid": 41583,
          "provider": "claude",
          "project": "my-app",      // working directory's last component
          "workingDirectory": "/Users/…/my-app",   // optional
          "startedAt": "…",
          "memoryBytes": 420000000,
          "processCount": 3,        // the session and its descendants
          "model": "claude-opus-5-5",   // optional, Claude only
          "contextTokens": 389000,      // optional, Claude only
          "lastActivityAt": "…",        // optional, Claude only
          "idleSeconds": 180,           // optional, Claude only
          "cacheTTLSeconds": 3600,      // optional, Claude only
          "parked": {                   // optional; while the app has it parked
            "reason": "shortfall",      // manual | shortfall
            "parkedAt": "…",
            "releaseAt": "…"            // optional
          }
        }
      ]
    }
  ]
}
```

Memory pressure and room for more sessions stay in `preflight --json`, which
exits 3 when memory is critically low. Its document is the app's Memory Guard
state: `level` (`ok` | `caution` | `critical`), `availableBytes`,
`sessionFootprintBytes`, `message` and related fields. It does not change
with schema 2.

## `refresh`, `switch` and `switch-pi`

```bash
limit-lifeboat refresh --json                 # every account
limit-lifeboat refresh <account-id> --json    # one account
limit-lifeboat switch <account-id> --json
limit-lifeboat switch-pi <account-id> --json
```

`refresh` with no id runs the app's normal refresh pass, or waits for the one
already running (`coalesced: true`). With an id, an account in a retryable
state (`read_failed`, `rotation_deferred`, `usage_paused`,
`credential_repair_required`) goes through the same workflow as its Retry
button. A healthy account is refreshed by a normal pass. `switch` runs the
app's switch workflow (provider gate, target preflight, rollback) as a
notification click does, without confirmation dialogs.

`switch-pi` changes only Pi's `openai-codex` default on the app's Mac.
Both the current and requested accounts need saved Pi logins. Link each
in [Settings](../README.md#pi-with-a-chatgpt-subscription). Pi handles
authentication when used. This command never launches a model or changes
the Codex CLI login. `previousAccountId` and `alreadyActive` refer to Pi
for this command. `accounts[].isActive` always refers to the native CLI.
When follow mode is on, a successful Codex `switch` also attempts a Pi
switch. Check `status --detail --json` for the resulting `app.pi` state.
Never infer Pi's default from the CLI flag or from a previous reading when
`app.pi.activeAccountId` is absent.

```jsonc
// success
{
  "schema": 2,
  "ok": true,
  "result": {
    "command": "switch",            // refresh | switch | switch-pi
    "accounts": [                   // refresh: the account(s) refreshed; switch: the target
      {
        "id": "…", "provider": "claude", "label": "Spare",
        "isActive": true,
        "lastRefreshed": "…",       // optional
        "ageSeconds": 4,            // optional
        "issues": []                // issue objects, as above (source "app")
      }
    ],
    "previousAccountId": "…",       // optional, switch
    "alreadyActive": false,         // optional, switch
    "coalesced": false              // optional, refresh
  }
}

// failure (exit 4 for app_not_running, otherwise 5)
{
  "schema": 2,
  "ok": false,
  "error": { "code": "app_not_running", "message": "Limit Lifeboat isn't running. Open Lifeboat, then try again." }
}
```

| `error.code` | From | Meaning |
| --- | --- | --- |
| `app_not_running` | CLI | No app is listening on the control socket |
| `insecure_socket` | CLI | The socket isn't a `0600` socket owned by you, or another user serves it. The CLI refused to use it. |
| `timeout` | CLI | No answer within 180 s. The app may still finish. |
| `protocol_error` | CLI | The connection closed early, or the response wasn't understood |
| `bad_request`, `unsupported_version`, `unknown_command` | app | The request was malformed |
| `account_not_found` | app | No saved account has that id |
| `busy` | app | Too many control requests at once |
| `needs_login`, `authorization_required`, `deferred`, `refresh_failed` | app | The refresh did not complete. `message` says why. |
| `switch_failed` | app | The switch did not happen. The previous login is unchanged or was rolled back. |

## Control socket

`refresh`, `switch` and `switch-pi` use a Unix domain socket the app creates at
`~/Library/Application Support/LimitLifeboat/control.sock`
(`LimitLifeboat-Dev` for development builds). The security design is in
[SECURITY.md](../SECURITY.md#app-control-socket). In short:

- the folder is `0700` and the socket `0600`;
- the server checks every peer's uid with `getpeereid` before reading;
- the client checks the socket and the server's uid;
- only the `refresh`, `switch` and `switch-pi` intents exist;
- each request goes through the same app workflow as its corresponding button.

Wire protocol, version 1. Over one connection the client sends one
newline-terminated JSON request, the app sends one newline-terminated JSON
response, and the app closes the connection. Requests are at most 16 KiB and
must arrive within 5 seconds.

```jsonc
// request
{ "v": 1, "id": "optional, echoed back", "command": "refresh" | "switch" | "switch-pi", "accountId": "UUID" }
// response
{ "v": 1, "id": "…", "ok": true, "result": { /* as above */ } }
{ "v": 1, "id": "…", "ok": false, "error": { "code": "…", "message": "…" } }
```

A peer the app does not accept is disconnected without a response.
