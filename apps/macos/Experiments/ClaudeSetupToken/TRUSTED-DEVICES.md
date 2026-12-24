# Sharing one named Claude setup token across your Macs

## Try the development app

Open **Settings → Trusted Macs → Manage trusted Macs** in Limit Lifeboat
Dev on each Mac. This flow uses manually exchanged codes. For passkey
sign-in and encrypted automatic delivery, see the separate
[opt-in relay preview](../../../relay/README.md). Neither flow changes the
distribution app or its saved logins.

1. On both Macs choose **Pair another Mac**, label the other device and exchange
   invitation codes. Use a trusted channel. Compare all six groups on the two
   screens, cancel on any difference and confirm the match on each Mac. Exchange
   confirmation codes, then choose **Trust** on each Mac. Finish within ten minutes.
2. Give the local automation token a short name and choose **Save in Keychain**.
   Standard development builds offer only two built-in samples. A provisioned
   private preview accepts a [Claude setup token](https://code.claude.com/docs/en/authentication#generate-a-long-lived-token)
   through a secure field. Never paste it into a code field, a chat or a shell.
3. Select **Offer access** beside one Mac. Copy the encrypted offer. The receiving
   Mac pastes it in **Exchange codes**, chooses **Review**, checks the name and
   sender, then confirms. Return the reply the same way. Offers contain no token.
4. Select **Send token** and approve the destination. Private sends also require
   local macOS authentication. Deliver the encrypted code and return the receipt.
   **Delivered** means the recipient saved it. A missing receipt leaves the sender
   waiting. To retry, create a fresh code. A newer revision supersedes older ones.
5. **Replace** changes the local token. Send the update to each approved Mac.
   **Stop sharing** generates a removal code. Return its receipt to confirm.
   **Forget** drops a pairing and its incoming tokens locally. Neither action can
   recall an offline copy or revoke access at Claude. Revoke any exposed tokens.
6. In the private preview **Run** sends one isolated Haiku prompt through the
   signed native CLI. This can use subscription quota. The launcher disables tools,
   checks the selected credential type and never changes the normal Claude login.
   A reported 401 disables that token locally. Account labels remain unverified.

### Storage and signing

Ordinary development builds use an isolated sample service in the file-based
login Keychain. The sample vault validates a fixed list of synthetic strings
on write, import and read. It cannot launch a live job. Sample devices cannot
pair with private devices.

For the private preview use a matching Apple Development identity and a
macOS development profile covering this device, the development bundle ID
and its Keychain group. Run from the repository root.

```sh
LIFEBOAT_SHARING_PROFILE="/path/to/development.provisionprofile" apps/macos/scripts/package-app.sh
```

The script embeds the profile and signs the development app with its own
Keychain access group. Keep the profile out of source control. The app checks
the running executable and signing team before accessing this group. It
explicitly requests the [data protection Keychain](https://developer.apple.com/documentation/technotes/tn3137-on-mac-keychains)
with synchronization off and [access while unlocked on this Mac](https://developer.apple.com/documentation/security/ksecattraccessiblewhenunlockedthisdeviceonly).
A failed read or write stops the operation. There is no downgrade to the
sample store. Closing the sheet discards the draft and unsent codes.

For this small preview, each Mac keeps its pair keys, named setup tokens,
grants and revision counters in one binary property list inside a single
Keychain item. An update matches the previous revision tag and replaces the
whole record before returning a receipt. The preview limits the encoded
record to 3,900 bytes. An oversized update leaves the prior record intact.
Each pair uses fresh keys. The comparison code covers both public keys,
timestamps, mode and protocol version. Authenticated HPKE binds each
confirmation and transfer to the pair, direction and purpose.

### Check protected storage with samples

Use [protected_test.py](DeviceTest/protected_test.py) on Apple silicon Macs
with the command line tools installed. Create a [Mac development profile](https://developer.apple.com/help/account/provisioning-profiles/create-a-development-provisioning-profile/)
covering both devices, the signing identity, and the test bundle
`com.limitlifeboat.test.protected` with its matching Keychain group.
A matching wildcard profile also works. Build once on the signing Mac
from the repository root. Use a new output directory outside the checkout.

```sh
driver=apps/macos/Experiments/ClaudeSetupToken/DeviceTest/protected_test.py
out="$(mktemp -d -t lifeboat-test)"
cp "$driver" "$out/"
/usr/bin/python3 "$driver" build "/path/to/development.provisionprofile" "$out/LifeboatKeychainTest.app"
printf '%s\n' "$out"
```

Copy the complete output directory over a trusted channel to the other Mac.
Keep it private because the embedded profile lists registered devices. Leave
the signing key on the build Mac. In that directory on **each** Mac run

```sh
/usr/bin/python3 protected_test.py check ./LifeboatKeychainTest.app
/usr/bin/python3 protected_test.py test ./LifeboatKeychainTest.app
```

`check` verifies local device coverage, signature, certificate and exact
entitlements without opening the vault. Run `test` in an unlocked login
session. It repeats the checks, writes and replaces a built-in sample,
rejects a stale write, reopens the item in a new process and deletes it.
It also reopens an encrypted delivery snapshot with a pending pairing
message in a new process and removes the test files and Keychain entry.
Check both PASS lines and the exit status. A failed cleanup prints a test
ID. After unlocking, use that ID in the same directory to remove the test
Keychain item.

```sh
printf 'clean\nquit\n' | ./LifeboatKeychainTest.app/Contents/MacOS/DeviceTest "<test-id>"
```

Look for `Result clean`. The signed driver also accepts the original
two-Mac commands with a fresh UUID per Mac. It always uses an isolated
sample namespace and the test group. It never opens the app's private
vault. The self-test needs no Claude login or network service.

### Test evidence and limits

A two-Mac test used [the test driver](DeviceTest/DeviceTest.swift) compiled
with the app's sharing sources and the file-based login Keychain.
Both Macs kept trust after restarting the driver. The receiving Mac used the
selected sample in Claude Code against a sandboxed loopback server before
and after replacement. It rejected tampering, stale messages and launch
after removal. The test deleted its Keychain entries on both Macs.

The signed driver passed the profile, certificate and entitlement checks
on both Macs. On the locked Studio, the protected write failed with
`errSecInteractionNotAllowed` (-25308) and left no item behind. Both
unlocked Macs passed the data protection Keychain self-test, including
stale write rejection and reopening the item in a fresh process.

Two separate runs tested protected transfers from Studio to Air and from
Air to Studio. In each run, both drivers confirmed the pairing and restarted.
The receiver stored no token during the offer and acceptance steps. It
rejected a tampered message, saved and acknowledged the valid sample,
then accepted a replacement. After restarting, it rejected the earlier
revision and kept the replacement. After removal and another restart, it
rejected replay of the replacement and stayed empty. Both Macs verified
cleanup after each run.

These tests used built-in samples in the test Keychain group. They did
not exercise the SwiftUI controls, the app's private vault or a live
Claude credential transfer.

The automatic delivery storage preflight passed on an unlocked MacBook Air
with a signed test build. The locked Studio refused protected storage.
This check used a pending sample pairing and no network service.

### Automatic delivery across two Macs

A separate drill used signed test processes on the physical Studio and Air,
a disposable software passkey and a private in-memory relay. The Studio
kept only synthetic issuer state in memory while locked. The Air used
the isolated data protection Keychain group. Both processes verified
the six comparison groups and exchanged pairing proofs.

After the first delivery, the test disconnected only the Air's relay
connection. The Studio queued a replacement and recorded it as waiting.
The Air kept the original sample across a process restart. Reconnecting
installed the replacement and returned a receipt. A final removal left
no selectable sample on the Air and no packets in the relay. The test
removed its Keychain item and local snapshot. This exercise did not test
system passkey prompts, the Settings UI or live Claude tokens.

## Account service design

The [relay preview](../../../relay/README.md) adds passkeys, background
delivery, encrypted local snapshots and retries. The remaining sections
describe the longer-term design, including per-record storage and recovery.
See [Automatic delivery](AUTOMATIC-DELIVERY.md) for the mailbox protocol,
crash recovery, handling of offline devices and rollout checks.

### What the owner does

1. **Name a token on the first Mac.** In a separate “Automation” section,
   choose “Add setup token”, approve Claude's browser flow once and name the
   result, for example “Work”. Show **Unverified membership** beside the name
   on every Mac. This Mac manages distribution for that token.
2. **Pair another Mac.** Sign into the same Lifeboat account with a passkey
   on both Macs. On the new Mac choose “Pair with another Mac”. Compare the
   verification codes on both screens and confirm locally on each Mac. A
   mismatch cancels the request. Pairing alone shares zero tokens.
3. **Choose access.** On the first Mac select “Work”, select the paired Mac,
   review the destination and approve with local authentication. The other
   Mac accepts the offer. Show “Waiting for Mac” until it confirms storage.
   Repeat for other Macs, with no extra Claude login while the token works.
4. **Launch deliberately.** Select “Work” for a new Claude Code job. Identify
   the selection throughout that job. Never assign a token by matching an email
   or plan. Keep normal logins available for interactive use, verified identity
   and usage windows. Never change a running job's credential.

One issuing Mac per token avoids competing writers. A receiver can use a
credential. It gets no authority to enroll another Mac for that token.
Anyone controlling the unlocked recipient may still copy a bearer credential.
Only pair personally controlled, trusted devices.

### Trust and delivery

```text
Issuing Mac                 Lifeboat relay                Receiving Mac
local approval   <---- public keys and challenge ---->   local approval
                    compare codes on both Macs
Keychain record  ---- encrypted per-device update --->   verify + commit
receipt status   <---- authenticated receipt ---------   Keychain record
```

The account service authenticates the owner and limits mailbox access to
enrolled devices. It can see account and routing IDs, public keys, timestamps,
sizes and traffic patterns. Keep token values, labels, provider identifiers
and prompts out of relay metadata, analytics, crash reports and logs. Assume
the relay can lie, replay messages, drop them or return stale device lists.

- **Pair.** Generate fresh Curve25519 key-agreement keys for each pair on
  each Mac. Bind an expiring single-use invitation, protocol version, owner
  ID, random pair ID, both device IDs, roles, nonces and both public keys in
  a canonical, length-delimited transcript. Display the first 96 bits of
  SHA-256 of that transcript as grouped hex on both screens. Compare all
  groups directly or over a separately trusted channel. Never ask the relay
  to vouch for the match. Expire unanswered invitations after ten minutes.
- **Pin.** After both confirmations, exchange fresh encrypted challenges
  to prove possession of the pinned keys in both directions. Persist the
  pairing only on local approval and successful proof. Never silently
  replace a pinned key, even after account recovery or reinstall.
- **Offer.** Send the destination a token-free, encrypted offer containing
  a random grant ID, source ID, label and deadline. Bind acceptance to the
  offer and pinned pair. Cancelled or expired offers release no credential.
- **Deliver.** Use [CryptoKit HPKE](https://developer.apple.com/documentation/cryptokit/hpke)
  in authenticated mode, as in the demo. Use a separate context for each
  packet and recipient. Bind the transcript hash, direction and message
  kind to HPKE info. Encrypt a snapshot containing the accepted grant and
  source IDs, random delivery ID, monotonic revision, action, issue time,
  deadline, known expiry if available, label and token. A removal contains no token. A
  grant represents one token on one recipient. A new share after removal
  needs a fresh grant ID and acceptance.
- **Commit.** Authenticate before parsing. Reject wrong roles, unknown
  versions, wrong pair or grant, malformed values, expired token deliveries
  and stale revisions. Only an explicitly accepted offer creates a new grant.
  Commit the revision and value together before acknowledging. A receiver
  may skip a missed revision because every update stands alone. Re-send
  the stored receipt for an identical retry without reapplying it. Reject
  conflicting payloads at the same revision. Bind receipts to the pair,
  grant, revision, action and random delivery ID. Never send a token digest.
- **Disconnect.** Retain the latest encrypted delivery for retry until its
  deadline. A receiver can use a locally accepted token while the issuing
  Mac or relay is offline, subject to provider acceptance. Distinguish
  delivery expiry from token expiry. A delayed authenticated removal still
  closes the grant. The relay cannot guarantee delivery or remote erasure.

### Local storage and launch boundary

Use the signed app in the user's login session as the only vault owner.
Target the [macOS data protection Keychain](https://developer.apple.com/documentation/technotes/tn3137-on-mac-keychains)
explicitly with `kSecUseDataProtectionKeychain`, a provisioned app-only
access group, `kSecAttrSynchronizable = false` and
[`kSecAttrAccessibleWhenUnlockedThisDeviceOnly`](https://developer.apple.com/documentation/security/ksecattraccessiblewhenunlockedthisdeviceonly).
Keep development and distribution services separate. The [base app entitlements](../../Packaging/LimitLifeboat.entitlements) omit this
access group. Only the provisioned preview adds it during packaging. Verify provisioning and locked-device behavior on two signed
development builds before accepting real secrets. Fail closed if unavailable.

| Keychain record | Protected value | Write rule |
| --- | --- | --- |
| Pair ID | Local private key, peer key, role, transcript hash, trust state | Never accept a key change in place |
| Source token ID | Label, setup token, version, known expiry, approved grant IDs | Issuing Mac alone edits and distributes |
| Recipient grant ID | Pair and source IDs, label, revision, delivery ID, ciphertext digest, state, token or removal marker | Single-item update before receipt |
| Pending delivery ID | Revision, destination, encrypted packet and receipt state | Retry the same packet after interruption |

Use opaque random IDs as lookup attributes. Keep labels and values inside
the encrypted item data. Serialize writes and launch decisions in the app.
Persist the source change first, reconcile pending deliveries from that
version on restart, and never reuse a revision for different data. Never
revive a missing trust record from relay data. Keep removal markers until
the pair is retired. If the local record is inconsistent, require re-pairing.

At each launch recheck pairing, grant, expiration and device unlock state.
Allow only an approved host and a verified Claude Code executable. Pass the
selected token in the child environment for that job alone. A host integration
must never return it over the existing [control socket](../../../../SECURITY.md#app-control-socket),
put it in argument lists or shell startup files, or grant tools access to it
through inherited environments. Treat a child environment as sensitive.
A compromised local account, debugger, or malicious host can expose it.
Keep tools off until child-process isolation has been verified.

### Replacement, loss and recovery

| Event | What the user sees and what changes |
| --- | --- |
| Replacement | Show delivery status per approved Mac. New launches use the latest accepted revision. Existing processes may need restarting. |
| Rejection | A 401 disables that grant locally. Stop without trying another account. A timeout or rate limit leaves the selection intact. |
| Remove one grant | Stop new distributions, enqueue an authenticated removal and require a durable token-free marker on the recipient before showing “Removed”. |
| Remove a Mac | Block new grants at the issuer and cancel queued token deliveries. Limit the mailbox to removal notices and receipts before retiring it. A disconnected Mac stays “Removal unconfirmed”. |
| Lost or compromised Mac | Treat every delivered or pending token as exposed. [Revoke affected authorizations](https://support.claude.com/en/articles/10310342-how-do-i-log-out-of-all-active-sessions) at Claude, replace them on a trusted Mac and distribute only to remaining devices. |
| Lost issuing Mac or erased vault | Restore Lifeboat account access separately. Revoke affected grants at Claude, mint replacements and pair again. Account recovery cannot recover vault keys. |

Keep Claude Code's rotating refresh tokens, the existing Lifeboat profile
store, automatic switching and usage records outside this feature. The
[Claude Code authentication rules](https://code.claude.com/docs/en/authentication)
give several credential sources precedence over a setup token. Reject
conflicting configuration and verify selection before sending any prompt.

### Evidence required before using real tokens

Use synthetic values for every test below. The interactive demo already
covers wrong-device delivery, packet damage, replay and replacement.

- Pair two signed Macs, reject a substituted public key, cancel halfway,
  retry after an expired invitation and verify that no grant appears.
- Lock a Mac, interrupt a write, reboot between commit and receipt, then
  retry out of order. Verify only the latest accepted value can launch.
- Keep a receiver offline while rotating and removing. Reconnect with an
  old queue, then reinstall it. Confirm that no retired grant returns.
- Run a selected job through the intended host. Check process arguments,
  logs, backups, relay contents and subprocess environments for test values.
  Verify a denied or expired token never falls back to a saved login.
