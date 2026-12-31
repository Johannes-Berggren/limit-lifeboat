# Limit Lifeboat

[Limit Lifeboat](https://limitlifeboat.com) switches Claude Code and Codex CLI
logins between your accounts on macOS, without breaking the rest of your setup.

Most account switchers copy a credential file and leave you to find out what
else changed. This one treats a switch as a transaction: it captures the
current login, stages rollback material, restores **only** the authentication
fields, then verifies which account it actually landed on. If another process
rewrites a credential while the switch is running, that external change wins
and the switch aborts rather than overwriting it. When a safe rollback is not
possible it keeps a protected recovery directory and says so, instead of
guessing.

Switching never touches `settings.json`, MCP server definitions, hooks,
permissions, or local history. Four optional features write to Claude Code's
settings, all off until you use them: the Memory Guard hook, the session
park hook and the [Claude in Chrome connection](#claude-in-chrome-across-account-switches),
which each change only their own entries, and budget modes, which set
a few model and effort keys and restore your previous values when you switch
back to Quality.

The menu-bar app also shows what every saved account has left — session,
weekly, and model-scoped windows for Claude, the 7-day window for Codex — so
you can see which account to move to before you move. Each gauge spans the
window from its start to its reset and traces how fast it has filled, so a
limit that will run dry before it resets shows as a red stretch at the end.

When that happens with agent sessions working, the app says so and offers to
park the least recently active Claude Code sessions, so the ones you starred as
important finish before the reset. A parked session stops at its next tool
call and continues when you resume it or the limit resets; nothing is killed
mid-request. Parking adds a `PreToolUse` hook the first time you use it, and the
hook lets everything through whenever the app is not running. Set
`LIMIT_LIFEBOAT_PARK=off` for sessions that must never be parked. When OpenAI supplies
earned Codex rate-limit resets, it shows the authoritative available count for
each Codex account.

Switching is manual by default; optional switching when the active account
reaches 5% session remaining or 1% weekly remaining is off until you explicitly
enable it. Near either switch point, usage refreshes every minute even when
automatic switching is off. Browser and desktop-app sessions are separate and
unaffected. Quotas stay separate and provider-enforced: nothing is pooled,
merged, or extended.

This monorepo contains the macOS app and its static Astro marketing site:

```text
apps/macos  Swift package, app packaging, and release tooling
apps/site   Astro website for limitlifeboat.com
```

## Requirements

- An Apple Silicon Mac running macOS 14 Sonoma or newer
- Claude Code and/or the Codex CLI for the providers you want to monitor
- Xcode 26, including the macOS 26 SDK, to build the native app
- Node.js 24 and npm to work on the website

Intel Macs are not supported.

## Install

Install the signed and notarized app with Homebrew:

```bash
brew install --cask Johannes-Berggren/tap/limit-lifeboat
```

Or download the DMG and its SHA-256 checksum from the
[latest GitHub release](https://github.com/Johannes-Berggren/limit-lifeboat/releases/latest),
open the DMG, and drag **Limit Lifeboat** to Applications. Limit Lifeboat runs
in the menu bar and does not add a Dock icon. GitHub Releases is the only
direct-download source for release artifacts.

If version 1.1.3 quits immediately after updating, overwrite the app in
Applications with version 1.1.4 or newer. Replacing the app bundle preserves
its Application Support and Keychain data.

## Guides

Longer write-ups live on the website. These are the ones that answer a specific
question rather than describing the app:

- [How to switch Claude Code accounts on Mac](https://limitlifeboat.com/guides/switch-claude-code-accounts-mac)
  — the official login flow, and how to change authentication without replacing
  the configuration around it.
- [How to check which Claude Code account is active](https://limitlifeboat.com/guides/check-active-claude-code-account)
  — the credential and the displayed identity are stored separately and can
  disagree. Why a switch can look finished before it is.
- [Claude Code lost your MCP servers or settings.json](https://limitlifeboat.com/guides/claude-code-lost-mcp-servers)
  — the four things that actually cause it, and the recovery order.
- [Claude Code account switchers compared](https://limitlifeboat.com/guides/claude-code-account-switchers-compared)
  — write scope, verification and rollback across claude-swap, CCSwitcher,
  clauth and the rest, plus which similarly named project is not a switcher.
- [Are multiple Claude Code accounts allowed?](https://limitlifeboat.com/guides/multiple-claude-accounts-allowed)
  — what the terms actually prohibit, separated from what people assume.
- [Fixing Claude Code login expired and repeated logouts](https://limitlifeboat.com/guides/claude-code-login-expired)
  — refresh tokens are single-use, and two processes renewing one is a race.
- [Why Claude Code and Codex usage numbers disagree](https://limitlifeboat.com/guides/claude-code-codex-usage-monitor-mac)
  — cost trackers, `/usage` and menu-bar monitors measure different things.

The [full index](https://limitlifeboat.com/guides) also covers Codex CLI
accounts, usage limits, and keeping work and personal accounts separate.

## How it works

- **Accounts register themselves.** Log in with `claude` or `codex login` in
  Terminal. On refresh, Limit Lifeboat detects the active account, links or
  creates its local profile, and saves an encrypted credential snapshot in
  macOS Keychain.
- **Usage stays current.** Claude usage is fetched from Anthropic with the
  account's saved OAuth credentials, with Claude Code's local `/usage` view as
  a fallback. Codex usage is fetched through the locally installed Codex app
  server for every saved account, with recent local session data as an
  active-account fallback. The menu hides percentages once a window resets,
  a reading is over 30 minutes old or the account needs a new login.
- **CLI default** marks the account selected for new terminal sessions on
  this Mac. When it needs a new sign-in, choose **Log In** or **Renew**.
  Claude can [prefill the email for saved memberships](docs/cli.md#sign-in-for-local-files).
  Choose **Mac usage** to [show another Mac’s accounts in the menu](docs/cli.md#view-usage-on-another-mac).
  The menu bar marks the source **REMOTE**. Choose **This Mac** to return to local accounts.
  To work with local files, [pin a local Terminal shortcut](docs/cli.md#open-a-local-shortcut-for-a-remote-membership)
  for a Claude membership. **Open locally** uses the shortcut on the Mac in front of you.
  You can [continue a live Claude Code session](docs/cli.md#continue-a-live-claude-code-session)
  on that Mac without changing your local login. An optional
  [standby terminal](docs/cli.md#reconnect-automatically-after-claude-exits)
  can reopen the same conversation after Claude exits.
- **Earned Codex resets stay explicit.** A reset badge appears only when the
  installed Codex app server exposes OpenAI's earned-reset capability. You can
  inspect backend-provided details and expirations, then confirm use of one
  reset for any saved Codex account. Per-account automatic use is off by
  default; when enabled for the active account, it runs only after a fresh hard
  `rate_limit_reached` reading. When that hard-limit response occurs, the
  enabled reset runs before automatic account switching is evaluated.
- **Switching is transactional and user-controlled.** Manual switching is the
  default, and switching at 5% session or 1% weekly remaining is off until you
  enable it. The first
  eligible account in your saved priority order must still have clearly more
  headroom. Every switch captures the current login, stages private rollback
  material, restores and validates the selected identity, then removes the
  temporary material. If the transaction detects another process changing a
  credential during the operation, that external change wins. A recovery path
  is retained and shown only when a safe rollback cannot be completed.
- **Warnings are optional.** The app can notify you when an account is nearing
  a limit or when a previously depleted account is likely available again.
- **Updates are user-controlled.** Sparkle checks the signed GitHub release
  feed daily by default and shows a quiet menu-bar affordance when an update is
  available. Limit Lifeboat installs an update only after you explicitly choose
  **Install and Relaunch**; automatic installation is disabled.

Add, rename, or remove accounts from the popover. Settings cover refresh
frequency, launch at login, automatic update checks, a compact icon-only menu
bar, organization-name visibility, and notifications. Automatic reset use is
configured separately on each Codex account's reset panel.
Browser, Claude Desktop, ChatGPT Desktop, and CLI sessions are separate:
switching affects only the corresponding CLI login unless you enable Pi follow mode.

For a provider with no saved accounts, **Connect** launches its official login
in Terminal. A connection card tracks sign-in, account verification, and the
first fresh usage reading; authorization, timeout, and usage failures stay
visible with recovery instructions. If Terminal cannot run the command, the
card explicitly asks you to paste the copied command instead.

During an app session, each successful account switch leaves a result card
until you dismiss it or start another operation. For Codex, it flags a
background server that still needs restarting and offers **Copy Restart
Command** and **Check Again**.
Rechecking reads the CLI login and compares server process generations; it
does not restart anything or claim that a new server or already-running
sessions have adopted the new account.

Per-account web dashboards can be opened from the account menu in isolated web
contexts. If a provider rejects an embedded login, open the dashboard in your
normal browser and use the app's browser-text import flow instead.

## Pi with a ChatGPT subscription

Pi can use the same ChatGPT account as Codex while keeping its own login.
First save the Codex account in Lifeboat so it can supply quota readings.

1. On this Mac, run `pi auth login openai-codex` and sign in to that account.
2. In **Settings → Pi · ChatGPT**, click **Save current Pi login**. Lifeboat
   matches both the workspace ID and email to exactly one saved Codex account.
3. Repeat for each account before switching away from it. Choose **Use in Pi**
   to change Pi alone, or use `limit-lifeboat switch-pi <account-id>`.

**Follow Codex switches in Pi** is off by default. When enabled, Lifeboat
tries to move Pi after a successful manual or automatic Codex switch. Both
Pi logins must be saved. A failed Pi switch leaves the Codex switch in place.
Existing sessions may keep their old login. Pi handles renewal on use and
may ask you to sign in again.

This supports the default `~/.pi/agent/auth.json` on this Mac. **Forget**
removes the local Keychain copy and leaves Pi signed in. Forgetting the last
copy stops monitoring. Removing the Codex profile also forgets its Pi copy.
Signing out in Pi leaves the saved copies in Keychain and blocks switching
until you sign back in to a linked account.

## Claude in Chrome across account switches

Claude Code finds the Chrome extension through the account it is logged in as,
and the extension can only be signed in to one account. So switching the CLI to
another account disconnects Claude in Chrome until you sign the extension in
again.

Settings > Claude in Chrome can give the connection its own login, which stays
put when the CLI switches:

1. **Sign in.** This runs `CLAUDE_CONFIG_DIR="$HOME/.claude-browser" claude auth login`
   in Terminal. Use the account and organization the extension is signed in to.
2. **Turn on "Stay connected when switching Claude accounts".** This adds a
   user-scope `browser` MCP server that runs the connection under
   `~/.claude-browser`, and adds `claude-in-chrome` to `deniedMcpServers` in
   `~/.claude/settings.json` to turn off the built-in connection. If Lifeboat's
   existing server lost its browser login setting, turning this on repairs it.
   If another server uses the name `browser`, rename it first.
3. **Start new sessions.** "Check Connection" confirms the connection reaches
   your browser. If you have several, the first browser tool call asks which to
   use.

What changes:

- Browser tools are named `mcp__browser__*` instead of
  `mcp__claude-in-chrome__*`, because Claude Code reserves the original name.
  Update any permission rules, skills or instructions that use the old name.
  Lifeboat doesn't edit your permission rules.
- The extension can ask you to allow a site even in bypass-permissions mode,
  which the built-in connection skips.
- The connection relies on `--claude-in-chrome-mcp`, an undocumented Claude Code
  option, so a Claude Code update can break it. Turning the setting off removes
  the server and the rule and brings the built-in connection back. The login
  stays for next time; `CLAUDE_CONFIG_DIR="$HOME/.claude-browser" claude auth logout`
  removes it.

## Command-line companion

The app ships `limit-lifeboat`, a CLI that prints what the app last recorded
and can ask the running app to refresh or switch. Turn on Settings → Command Line & Status Line → "Install the
limit-lifeboat command" to link it into `~/.local/bin`; the link points into the
app, so it updates with it. To build it yourself instead:

```bash
swift build --package-path apps/macos -c release --product limit-lifeboat
limit-lifeboat status
limit-lifeboat status --json | jq '.accounts[] | select(.isActive)'
```

`status` lists every saved account with its windows, `list` omits usage,
`active` shows only the account each provider's CLI is logged into, `history`
prints saved usage history (`--days N`, default 7), and `sessions` lists the
running Claude Code and Codex sessions. `--json` emits a versioned schema
(currently 2, documented in [docs/cli.md](docs/cli.md)) meant for status
lines, tmux, bar widgets and scripts. `status --json --detail` adds each
account's issues; `--schema 1` prints the original schema 1 document. Every
reading carries `ageSeconds`, because a cached number is only useful next to
how old it is.

`limit-lifeboat refresh [account-id]` and `limit-lifeboat switch <account-id>`
ask the running app to do the work, over a private socket only your user can
reach (see [SECURITY.md](SECURITY.md#app-control-socket)). The app runs them
through the same refresh and switch workflows as its own buttons, including
preflight and rollback. With the app closed they exit 4 with
`app_not_running`. Capture, rename and remove stay in the app.

`statusline` prints one compact line with what is left of each active
account's tightest limit — `claude 15% left! · codex 94% left` — where `!`
means warning or depleted and `?` means the reading is over 30 minutes old.
"Show usage in Claude Code's status line" in the same Settings section wires it
into Claude Code for you (it never replaces a status line you already have). To
do it by hand, in `~/.claude/settings.json`:

```json
{ "statusLine": { "type": "command", "command": "limit-lifeboat statusline" } }
```

Inside Claude Code it also reads the session JSON Claude Code pipes in. It adds
the session's prompt cache (`cache 42m` left, or `cache cold 350K` for what the
next message re-reads), and uses Claude Code's own 5h/7d numbers when the app's
reading is stale. It reads a pipe, socket or file (Claude Code uses a socket), never a terminal, and gives
up after 150 ms, so a shell prompt or tmux that hands it a descriptor nobody
closes is never blocked.

`preflight` checks this Mac directly rather than the store: it counts running
Claude Code and Codex sessions (including the tools and servers they started),
reports free memory, and exits 3 when memory is critically low — so
`limit-lifeboat preflight && claude` refuses to start another session that
could freeze the machine. The app can also install a Claude Code hook that
holds the first prompt of a new session in the same situation (Settings >
Sessions & Memory) — at most once an hour across the Mac, so a retry or the
next session goes through. Set `LIMIT_LIFEBOAT_MEMORY_GUARD=off` in the
environment of an orchestrator whose sessions should never be held.

The read commands never contact a provider and never write to the store: a
status line redraws on every shell prompt, so it has to be cheap and incapable
of spending quota to report on quota. The CLI never touches a credential
either, not even for `switch`. Switching needs Claude Code's provider-owned
Keychain item, whose access control trusts specific code signatures, and a
second process writing credentials beside the app is the exact failure this
project exists to prevent. So `switch` only asks the app, and the app does
the switch.

## Privacy and security

Limit Lifeboat has no analytics, advertising, or product telemetry. Account
profiles and usage history are stored locally under
`~/Library/Application Support/LimitLifeboat`; settings use the standard macOS
preferences domain `com.limitlifeboat.app`. App-managed credential snapshots
are encrypted by macOS Keychain under the service
`com.limitlifeboat.app.credentials`.

The app discovers Claude Code's provider-owned `Claude Code-credentials`
Keychain item through Security.framework, then reads and updates its secret
through the same hardcoded `/usr/bin/security` path used by Claude Code. It
never intentionally creates or deletes that item, takes ownership of it, or
rewrites its partition list, and credential bytes are normally passed to
updates only through standard input. There is one exception: `security`'s
interactive reader has a fixed ~4096-byte line buffer, so a merged credential
larger than that — routinely the case when sibling keys such as `mcpOAuth` are
preserved — is written by a direct `add-generic-password -U … -X <hex>` call
instead, which carries the secret as an argv element. On macOS argv is visible
to other processes running as the same user, so that fallback trades a
same-user exposure window for the ability to switch at all; `security` is the
only writer the item's ACL trusts, and a native `SecItemUpdate` would prompt on
every switch. Logged invocations redact the secret in both paths.

Because Apple's `-U` operation is an upsert, the app brackets every update
with complete item-identity and value checks. A detected
external replacement aborts without retrying or rolling back over the outside
change. The command-line helper cannot atomically target a persistent Keychain
reference, so a replacement in the narrow interval between the precheck and
the upsert can already have been updated or recreated before the postcheck
detects it. Legacy Keychain modification timestamps also have one-second
granularity, so after the helper may have written, any later failure retains
recovery material and asks for a retry instead of automatically restoring a
possibly stale value. Background refreshes inspect lock and ACL state without
UI and do not launch `security` when authorization is absent or the Keychain is
locked. They also never switch the live CLI account. Codex
usage checks and reset redemptions run from private temporary copies of the
selected saved account. If Codex rotates a token, the app merges it back only
when the stored and live credential fingerprints still match; a newer external
CLI login always wins. If macOS requires authorization, the app keeps the last
reading and waits for an explicit retry, capture, removal, or account switch.

Network access is limited to the services needed for the selected features:

- Anthropic endpoints for Claude account identity, token refresh, and usage
- OpenAI endpoints through the locally installed Codex app server for isolated
  account verification, token refresh, current usage readings, and earned-reset
  redemption after confirmation or per-account opt-in
- GitHub Releases for the signed update feed and update downloads
- Claude or ChatGPT web dashboards when you explicitly open one in the app

Embedded dashboards use isolated web data stores that are separate from your
normal browser. Terminal Automation, notifications, and launch at login are
optional macOS permissions or settings. The app deliberately does not use App
Sandbox because switching must read and update provider-owned CLI files; its
release entitlement is limited to Apple Events automation for opening
official login commands in Terminal.

The website uses no analytics, cookies, forms, or external fonts. Vercel may
retain ordinary infrastructure request logs as part of hosting the static
site; those logs are not Limit Lifeboat product analytics.

Earned resets are an OpenAI-provided subscription feature reported and
enforced by the Codex backend. Limit Lifeboat does not fabricate quota, bypass
rate limits, or turn paid usage credits into resets. Older Codex versions and
the local session-log fallback cannot expose or redeem them, so the reset badge
is hidden in those cases.

Please report security issues through
[GitHub private vulnerability reporting](SECURITY.md), not a public issue.

## Migrating from LLM Usage Monitor

First launch can detect data from the pre-release **LLM Usage Monitor**
identity (`com.johannesberggren.LLMUsageMonitor`). Migration begins only after
you approve it. The legacy Application Support directory and Keychain items
are retained as rollback material; migration does not delete or rewrite them.
You can choose **Start Fresh** to leave the legacy data untouched.

For durable Keychain authorization, migration runs only from a Developer
ID-signed Limit Lifeboat release. Quit LLM Usage Monitor before migrating. If
Limit Lifeboat already has non-empty data, automatic migration stops rather
than merging or overwriting either data set.

Notification permission, Terminal Automation access, launch-at-login
registration, and embedded dashboard sessions belong to the new app identity
and may need to be configured again.

## Development

See the [provider compatibility review](docs/provider-compatibility.md) for the
latest reviewed Claude Code and Codex contracts and regression coverage.

Run the native tests and create a local app bundle from the repository root:

```bash
swift test --package-path apps/macos
apps/macos/scripts/package-app.sh
open "apps/macos/dist/Limit Lifeboat.app"
```

Do not use `swift run`: notifications, Automation, and Keychain identity rely
on running from an application bundle. Local packaging uses an Apple
Development identity when available and otherwise falls back to ad-hoc
signing. It defaults to the visibly named **Limit Lifeboat Dev** variant, whose
bundle ID, preferences, Application Support folder, and app-owned Keychain
items are isolated from the installed release; updates and launch at login are
disabled, and it leaves hooks and the `limit-lifeboat` link pointing at the installed app
alone when it starts.
It shows **DEV** in the menu bar, and it never renews an idle Claude login on its
own: the installed app may hold the same login, and each renewal token works once.
Claude Code's own config is still shared, so its settings toggles change the real
files. Quit the copy in `apps/macos/dist` before rebuilding it.

Keychain integration tests create disposable temporary Keychains, scope every
query to them, and never add them to the user's search list or touch the login
Keychain. The additional end-to-end discovery test is opt-in:

```bash
RUN_DISPOSABLE_KEYCHAIN_TESTS=1 swift test --package-path apps/macos \
  --filter testDisposableCustomKeychainDiscoveryAndPinnedAccessIntegration
```

### Troubleshooting keychain prompts

**Claude's shared security helper needs access to the credential.** Open the
menu bar popover, choose **More → Authorize Claude Keychain Access…**, read the
explanation, then enter your macOS password once and choose **Always Allow** in
the native Keychain dialog. The requester is named `security`, because Limit
Lifeboat deliberately uses Claude Code's `/usr/bin/security` storage identity.
Choosing only **Allow** grants access for that operation but does not make it
durable, so the app keeps the authorization action available and does not
retry automatically.

Background refreshes, login watchers, popover opens, and `/usage` probes are
noninteractive. The `/usage` fallback launches Claude only when a valid OAuth
token has already been read and injects it as `CLAUDE_CODE_OAUTH_TOKEN`; it
never launches Claude to make the CLI read Keychain itself.

If the app reports duplicate or malformed Claude items, it deliberately does
not choose, rewrite, or delete one. Quit workspace builds and relaunch the
stable app in `/Applications`, or explicitly recreate the Claude login.

**App-owned snapshot access in dev builds may re-prompt after every rebuild.**
Ad-hoc signed bundles get a per-build `cdhash` grant that dies with the next
build. `package-app.sh` auto-picks an Apple Development identity (or honors
`SIGN_IDENTITY`), which keeps the app's code requirement stable across
rebuilds. This does not change Claude's provider-owned item, whose requester is
the stable `/usr/bin/security` helper described above.

**Never replace a running bundle.** `manage-workspace-app.sh check` refuses
to overwrite a live app; quit it first. Swapping the binary under a running
process breaks keychain code-signature verification (`errSecCS*` errors and
"Quit and relaunch" messaging).

Install website dependencies and run the static Astro site with:

```bash
npm ci
npm run site:dev
npm run site:check
npm run site:build
```

See [RELEASING.md](RELEASING.md) for Developer ID and Sparkle signing,
notarization, GitHub Release, Homebrew, and website rollout procedures.

## License

Limit Lifeboat is available under the [MIT License](LICENSE). Packaging copies
this license into the distributed application bundle.
