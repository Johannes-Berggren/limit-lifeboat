# Claude setup token experiment

The developer probe can launch one Claude Code prompt at a time with a
[manually named setup token](#launch-by-name). A separate [two-Mac
demo](#two-mac-pairing-demo) can deliver and replace encrypted test values.
**No real credential crossed devices.** The development app now includes
[Trusted Macs](TRUSTED-DEVICES.md#try-the-development-app), a separate
Settings sheet with persistent Keychain storage. The launcher and app use
the same isolated Claude Code runner. The command-line experiments are
excluded from the bundle. Distribution builds do not enable sharing.

## Live results

On December 21, 2026, Claude Code 2.1.337 on macOS issued setup tokens
in two browser flows targeting Max and Team Premium. **Both profile reads
were denied.** Neither token could confirm which membership was authorized.

The probe groups HTTP 403 and HTTP 401 with `insufficient_scope` into the
same result. It did not retain the exact response. Neither attempt reached
the UUID comparison or usage request. This check cannot establish membership
for automatic linking.

A separate live test on 2.1.337 used a fresh browser approval targeting Max.
We started with an empty temporary home and config directory, checked that
`auth status` reported no login and supplied the new token only through
`CLAUDE_CODE_OAUTH_TOKEN` in the child environment. The CLI selected
`oauth_token`. One print-mode turn with `--model haiku`, tools and MCP
disabled, and session persistence off returned the exact random challenge.
Without the override the isolated CLI again reported no login. This tests
the standalone CLI. It does not verify billing identity or a host integration.

## Launch by name

This opt-in terminal session is independent of installed Lifeboat accounts.
There is no need to save a profile on this Mac. Choose short names such as
`personal` and `work`. Each name represents a manually supplied token with
**unverified membership**. It has no associated email, usage or billing
information. Closing the launcher discards all names and local token references.

For the synthetic test, skip to [What works offline](#what-works-offline).
For a live session use a private terminal with the native, signed Claude Code
binary. Each `run` submits a single Haiku prompt and can consume quota.

```sh
swift build --package-path apps/macos --disable-keychain --product ClaudeSetupTokenProbe
probe="$(swift build --package-path apps/macos --show-bin-path)/ClaudeSetupTokenProbe"
"$probe" --session "$(command -v claude)"
```

| Command at the launcher prompt | Effect |
| --- | --- |
| `add work` | At the hidden prompt, enter a [setup token](https://code.claude.com/docs/en/authentication#generate-a-long-lived-token) for this name. |
| `add personal` | Add a second token without changing the first. |
| `list` | Show names and their unverified status. |
| `run work` | Enter one line of up to 2,048 bytes at the prompt. |
| `run personal` | Launch a new process with this selection. |
| `replace work` | Enter a replacement at the hidden prompt. Invalid input leaves the old value intact. |
| `remove work` | Forget that name locally. This leaves its authorization at Claude intact. |
| `quit` | End the session. |

Use lowercase ASCII letters, digits, dots, underscores and hyphens, starting
with a letter, up to 48 characters. Never put tokens on command lines, in
chat, in the prompt text or on shared clipboards.

The launcher rejects conflicting provider variables and checks the native
Claude Code Developer ID signature before starting a child. It uses a fresh
temporary home and working directory for each turn, with a minimal environment.
It checks that `auth status` selects `oauth_token` before sending the prompt
over stdin. The [print-mode flags](https://code.claude.com/docs/en/cli-reference)
disable tools, slash commands, session persistence and MCP discovery. A
reported HTTP 401 removes only the rejected name. Other failures stop the
turn. The launcher never retries with a different login.

Use only on a trusted, personally controlled Mac. The probe trusts installed
system policy and the signed binary. It places the selected token in the
child environment, which a local observer with sufficient privileges could
read. Temporary directories are removed on normal return. Abrupt termination
can leave files behind. Swift does not guarantee erasure of all memory copies.
This terminal experiment has no persistent vault, interactive coding session or host integration.

## Two-Mac pairing demo

The demo generates a fresh 256-bit random fixture for each delivery. It
cannot import a credential or launch Claude. It uses [CryptoKit HPKE](https://developer.apple.com/documentation/cryptokit/hpke)
in authenticated mode with a fresh context for each update. Both device
keys are ephemeral. A single pairing covers one sender and one receiver.

Build on each Mac from the repository root.

```sh
swift build --package-path apps/macos --disable-keychain --product LifeboatPairingDemo
demo="$(swift build --package-path apps/macos --show-bin-path)/LifeboatPairingDemo"
```

1. Run `"$demo" send` on one Mac and `"$demo" receive` on the other.
2. Exchange the two public keys. Paste just the value after `Public key`.
   Compare the codes directly on both screens or over a separate trusted
   channel. If they match, enter the other Mac's code on each Mac.
3. Enter `issue` on the sender. Copy just the value after `Packet` to the
   receiver. The revision and fingerprint should match on both Macs.
4. Issue a replacement. Replay the first packet and check `status` on the
   receiver. It should reject the replay and keep the replacement.
5. Enter `remove` and deliver the removal packet. Check that `status` says
   `Active none`. Enter `quit` on both devices.

We ran this across two Macs and compared the codes through their enrolled
host sessions. Both receipts matched. Altering a packet or replaying an
old one left the current fixture intact. Replaying the replacement after
removal failed.

The receiver accepts only newer authenticated revisions. Fixtures expire
after ten minutes with up to one minute of clock skew into the future.
Removal remains valid if delayed. Each process holds its state in memory
and restarting requires a fresh pairing. This demo assumes a trusted way
to compare codes and makes no guarantee that a relay delivers removal.
It cannot revoke an authorization at the provider.

## What works offline

Run from the repository root on macOS with Node 22+ and Claude Code installed.

```sh
swift test --package-path apps/macos --disable-keychain --filter ClaudeSetupTokenProbeTests
probe="$(swift build --package-path apps/macos --show-bin-path)/ClaudeSetupTokenProbe"
node apps/macos/Experiments/ClaudeSetupToken/offline.mjs "$(command -v claude)" "$probe"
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
- The named launcher selected the expected credential for four successful
  turns, including a replacement. A synthetic 401 cleared only the rejected
  name. Both rejected and manually removed names refused subsequent launches.
  The fixture mode only accepts built-in test values and a fixed prompt.

The Swift tests simulate profile and usage responses, including two
memberships with the same email and account UUID. They also check pairing,
wrong-device delivery, packet integrity, missed deliveries, expiration,
replacement and replay after removal.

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

The `--check` command reads the token from the controlling terminal, queries Anthropic's
profile endpoint and compares **both** UUIDs. It requests usage only after
a match. It refuses redirects, prints fixed messages and never stores,
refreshes or distributes the token. It makes no inference request. A successful
check does not establish the token's lifetime or prove how it was issued.

| Result | Meaning |
| --- | --- |
| Exit 0 | Both UUIDs match and the usage response contains recognized windows. |
| Exit 1 | Input, terminal or local profile unavailable. |
| Exit 2 | The check could not confirm both capabilities. Read the message for the specific cause. |

After testing, [revoke each test token individually](https://support.claude.com/en/articles/10310342-how-do-i-log-out-of-all-active-sessions).
Discarding a local copy leaves the provider authorization in place.
