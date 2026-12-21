# Claude setup token experiment

We tested two questions separately. Can Claude Code run a real prompt using
only a setup token? Can two Macs deliver and replace an encrypted test value?
Both checks passed. **No real credential crossed devices.** The packaged
app and companion CLI exclude both experiments.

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

After testing, [revoke each test token individually](https://support.claude.com/en/articles/10310342-how-do-i-log-out-of-all-active-sessions).
Discarding a local copy leaves the provider authorization in place.

## Proposed pairing design

Keep verified Lifeboat accounts and their rotating refresh tokens on each
Mac. An optional, separate setup token could serve explicitly selected
automation jobs.

1. **Pair devices.** Each Mac generates a device key and keeps its private
   key in the local Keychain. A Lifeboat account identifies the owner's
   devices. Adding a Mac requires approval on a trusted device and a
   matching verification code on both screens.
2. **Choose what to share.** The owner labels the setup token and approves
   each destination. Show the label as unverified. Never infer a membership
   from email or plan, attach cached usage, or auto-switch to it.
3. **Deliver and launch.** Encrypt separately for each approved recipient.
   A relay holds only ciphertext and routing metadata. A device rejects
   older versions, keeps the latest secret in its device-only Keychain and
   supplies it only to the selected Claude Code process. Stop on competing
   credentials or rejection. [Replacing a token requires a new session](https://code.claude.com/docs/en/env-vars).
4. **Remove a device.** Stop future deliveries immediately. A disconnected
   Mac can still hold a working copy. Show which tokens require provider
   revocation and distribute replacements only to the remaining devices.

Before building a relay, test an explicitly selected local launch through
the intended host, including rejection and replacement. Keep interactive
sign-in available for jobs that need verified membership or full usage.
