# Claude setup token experiment

Can two Macs run Claude Code with the same setup token and still keep separate
local logins? This experiment checks credential selection and what Lifeboat
can verify before it trusts an account. It adds no sync service or storage.
The packaged app and companion CLI exclude the probe.

## What works offline

Run from the repository root on macOS with Node 22+ and Claude Code installed.

```sh
node apps/macos/Experiments/ClaudeSetupToken/offline.mjs "$(command -v claude)"
swift test --package-path apps/macos --disable-keychain --filter ClaudeSetupTokenProbeTests
```

The Node script gives the installed CLI two temporary homes, synthetic
credentials and a loopback server. A macOS sandbox limits network access to
the fixture port. It runs print mode and the streaming JSON interface used by
SDK clients. The server checks which bearer token actually arrives.

The following checks passed on Claude Code 2.1.353.

- Two simultaneous processes used the same token. Starting a new stream
  with another token changed only that process.
- A simulated 401 surfaced as an error. The CLI left the second home's
  saved file credential intact and never sent it to the fixture.
- Even an invented token produced a successful `auth status` with
  `authMethod=oauth_token`, no account or organization and no login end
  date. An API key took precedence in the status check.

This covers CLI behavior against a test server. Acceptance by Anthropic,
a live host integration, interactive sessions and actual device pairing
are separate checks. The Swift tests simulate profile and usage responses,
including two memberships with the same email and account UUID.

## Check one membership locally

The first two commands only build the probe and locate the binary.
Inventory reads saved profile metadata and usage snapshots without opening
Keychain. It prints counts only.

```sh
swift build --package-path apps/macos --disable-keychain --product ClaudeSetupTokenProbe
probe="$(swift build --package-path apps/macos --show-bin-path)/ClaudeSetupTokenProbe"
"$probe" --inventory
```

The optional live check requires an existing Claude profile in the installed
app. Replace `PROFILE_ID` below with its local ID from
`limit-lifeboat list --json`. Use a private terminal
and a [setup token](https://code.claude.com/docs/en/authentication#generate-a-long-lived-token)
for the intended organization. Running `claude setup-token` requires browser
approval and displays a secret. Keep it out of chat, arguments, shell history,
logs and shared clipboards. Enter it only at the hidden prompt.

```sh
"$probe" --check PROFILE_ID
```

The probe reads the token from the controlling terminal, queries Anthropic's
profile endpoint and compares **both** UUIDs. It requests usage only after
a match. It refuses redirects, prints fixed messages and never stores,
refreshes or distributes the token. It makes no inference request. A successful
check does not establish the token's lifetime or prove how it was issued.

| Result | Meaning |
| --- | --- |
| Exit 0 | Both UUIDs match and the usage response contains recognized windows. |
| Exit 1 | Input, terminal or local profile unavailable. |
| Exit 2 | The check could not confirm both capabilities. Read the message for the specific cause. |

## Before attempting sync

- If the token cannot prove membership, stop automatic linking. A matching
  email, plan name or saved login can point to a different organization.
- If only usage is denied, a primary Mac could supply timestamped readings
  from its ordinary login. Show when those readings go stale or reset.
- Validate the host launcher separately. Competing credentials can change
  billing. [Environment tokens](https://code.claude.com/docs/en/env-vars)
  apply to a process and replacement requires a new session.
- Confirm provider revocation and replacement before sharing any real secret.
  Unpairing cannot invalidate an already delivered bearer token. Keep regular
  rotating refresh tokens device-local.
