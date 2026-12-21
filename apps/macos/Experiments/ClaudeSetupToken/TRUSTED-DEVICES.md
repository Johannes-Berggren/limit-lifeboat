# Sharing one named Claude setup token across your Macs

**Design proposal.** The current [launcher](README.md#launch-by-name) keeps
names in memory. The [pairing demo](README.md#two-mac-pairing-demo) sends
random values. No service, Keychain vault or connection between the two
experiments exists yet.

## What the owner does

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

## Trust and delivery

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

## Local storage and launch boundary

Use the signed app in the user's login session as the only vault owner.
Target the [macOS data protection Keychain](https://developer.apple.com/documentation/technotes/tn3137-on-mac-keychains)
explicitly with `kSecUseDataProtectionKeychain`, a provisioned app-only
access group, `kSecAttrSynchronizable = false` and
[`kSecAttrAccessibleWhenUnlockedThisDeviceOnly`](https://developer.apple.com/documentation/security/ksecattraccessiblewhenunlockedthisdeviceonly).
Keep development and distribution services separate. The [current app
entitlements](../../Packaging/LimitLifeboat.entitlements) do not declare this
access group. Verify provisioning and locked-device behavior on two signed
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

## Replacement, loss and recovery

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

## Evidence required before using real tokens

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
