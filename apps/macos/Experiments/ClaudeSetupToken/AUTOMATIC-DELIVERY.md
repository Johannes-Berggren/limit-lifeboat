# Automatic delivery to trusted Macs

The [opt-in relay preview](../../../relay/README.md) implements this design
in configured development builds. The [manual preview](TRUSTED-DEVICES.md)
remains available separately. Both limit sharing to named Claude Code setup
tokens. Interactive logins, rotating refresh tokens and usage tracking stay
local. The relay has no production deployment.

The implementation uses 90-day device registrations, signed requests,
polling, a numeric pagination cursor and a single encrypted snapshot with a
Keychain pointer. The per-record storage and notification details below
remain design goals. The [setup guide](../../../relay/README.md) covers
current behavior and testing limits.

## What happens on a trip

1. Before leaving, sign in to the same Lifeboat account with a passkey
   on both Macs. On the Air choose **Pair** beside the Studio. On the Studio
   accept the request. Compare the six groups on both screens and confirm on
   each within ten minutes. The apps exchange proofs automatically.
2. On the Studio offer **Work** to the Air. The Air shows the issuing Mac
   and the unverified label. Accept once for that source and device,
   including future replacements. The Air needs no saved Claude account.
   After acceptance, authenticate locally on the Studio to send.
3. When replacing Work on the Studio, review the selected, previously
   approved Macs and authenticate once for that exact batch. A new device
   always needs its own offer. Each Mac gets its own encrypted update.
4. If the Air is offline, the Studio can go to sleep once the relay has
   stored the update. On reconnect the unlocked Air saves it, sends a
   receipt and uses the new value for the next explicitly selected job.
   No clipboard, second Claude login or simultaneous connection is needed
   for a replacement. Claude itself still needs connectivity.

The issuer shows each destination separately. **Queued on this Mac** means
upload is pending. **Waiting for Mac** means the relay accepted the packet.
Only the peer's authenticated receipt changes that to **Delivered**.
**Needs approval** means the delivery window closed without confirmation.
**Removal unconfirmed** stays visible until a removal receipt arrives.

## Trust and transport

Use a new wire version, separate Keychain services and fresh pair keys.
Never upload or auto-upgrade the manual LL1 vault. The owner opts in and
pairs again. A passkey session permits discovery and account management.
It cannot approve a pair, replace a pinned key or recover a vault.

Each installation registers a separate device authentication key after
account sign-in. Use short-lived, device-bound sessions for mailbox
requests over TLS. Enforce account, sender, destination, size and rate
limits at the service. A pending device may exchange enrollment messages
only. Device names and account labels cannot identify a trusted key.

Use the [pair transcript and authenticated HPKE](TRUSTED-DEVICES.md#trust-and-delivery)
with the environment and sample/private mode included. Pin both ends
after local confirmation and proof of possession. Bind the version,
transcript, direction, message kind and random message ID to each packet.
Authenticate the envelope before parsing the inner payload. Match owner,
devices, pair, source, grant, revision, action and delivery ID against
local state. A recipient has no right to issue updates on that grant.

| Relay operation | Contract |
| --- | --- |
| Start or answer pairing | Exchange public keys, nonces and proofs under a single-use request ID. Expire after ten minutes. |
| Put message | Store immutable ciphertext for one destination and random message ID. Identical retries succeed. Conflicting bytes for that ID fail. |
| List pending messages | Return bounded pages with an opaque cursor. Resume on launch, wake, unlock, reconnect and periodically while running. A notification only prompts a fetch. |
| Acknowledge message | Remove one mailbox entry after the client has durably handled it. This acknowledgment has no effect on the issuer's delivery status. |
| Cancel message | Best-effort deletion of an outstanding packet. Revoking access also requires a separate encrypted removal. |

Keep only routing IDs, device public keys, expiry, size, transport state
and ciphertext at the service. Traffic patterns remain visible. Keep
grant and source IDs, labels, tokens, prompts and receipt details inside
the encrypted payload. Exclude packet bodies and sensitive fields from
logs, traces, metrics and crash reports. No token hashes in receipts.
Assume the service can drop, reorder, replay or withhold messages.

## Delivery and recovery

The [manual vault](../../Sources/LimitLifeboatSharing/SharingVault.swift)
increments the revision on every send, rejects duplicates and expires
most codes after ten minutes. Calling it again on every network timeout
would lose the identity of the original send. Replace the single 3,900-byte
preview item with [separate protected records](TRUSTED-DEVICES.md#local-storage-and-launch-boundary)
before adding a transport.

1. **Approve.** Serialize edits on the issuing Mac. Persist the source
   version and exact approved grant IDs together, bound to the current
   pinned keys. Invalidate pending approvals on a source or trust change.
   Never expand this list from the server's device directory.
2. **Queue.** For each still-approved grant, atomically record the next
   revision, source version, fresh delivery ID, deadline and sealed snapshot
   in its outgoing record before any upload. Reconcile missing entries on
   restart from the approved version. Never reuse a revision for new bytes.
   Abort on inconsistent records, overflow or a failed Keychain write.
3. **Upload.** Recheck trust and revision before each attempt. Retry the
   exact stored bytes with exponential backoff and jitter. Honor server
   retry delays. Resume from pending entries after an interrupted page or
   stale cursor. A mailbox session failure pauses transport and requests
   Lifeboat reauthentication. It does not invalidate a Claude credential.
4. **Receive.** Defer locked or unavailable storage without acknowledging.
   After authenticating, check for a retry of an existing commit first.
   Only an accepted grant permits installation. Check the authenticated
   deadline and any known token expiry. For a newer revision, commit the
   full snapshot, revision, delivery ID, local ciphertext digest and
   receipt data in one protected update. Skipped revisions are safe because
   the latest snapshot is complete. A removal writes a token-free terminal
   marker, even if it arrives before the offer.
5. **Confirm.** After commit, queue the encrypted receipt durably before
   acknowledging the incoming mailbox entry. On restart recover the same
   sealed receipt from the committed record. An identical retry of the
   latest delivery returns its receipt without reinstalling the token or
   clearing a local rejection. Ignore lower revisions. Reject conflicting
   bytes at the same revision. The issuer accepts a receipt only for the
   current grant, revision, action and delivery ID from the pinned peer.

Proposed limits are ten minutes for pairing and initial offers, and seven
days for an approved install or replacement, capped by known token expiry.
An expired packet cannot install a credential. A late receipt may still
confirm a prior commit if the delivery remains current. If confirmation is
missing, require fresh local approval and a higher revision to send again.
Receipt and removal mailboxes also have bounded retention. The issuer
keeps retrying a pending removal beyond relay retention. Honor a valid
removal even after its transport deadline and keep the marker until the
pair is retired. Sharing again requires a new grant and acceptance.

On removal, first block new sends and cancel queued installs locally.
An offline recipient may still possess a working token or receive an old
packet before the removal. A compromised device can copy a bearer token.
For loss or suspected exposure, follow the [provider revocation and recovery steps](TRUSTED-DEVICES.md#replacement-loss-and-recovery).
An accepted removal blocks future launches. It cannot stop an existing job.

## Rollout checks

Start with two signed Macs and synthetic values on a local test relay.
Keep private delivery disabled until these results are reproducible.

| Interruption or fault | Required result |
| --- | --- |
| Substitute a device key, mix sample and private modes, or cancel an offer | No trust or token release from the failed step |
| Kill the issuer before upload, or lose the upload response | Resume only approved work, with one immutable packet per destination and revision |
| Lock the Air or fail its Keychain write | No receipt or mailbox acknowledgment until commit |
| Disconnect after commit, then restart both Macs and replay the packet | One installation, a valid receipt and no rollback |
| Deliver replacements out of order or substitute a receipt from another Mac | Only the latest committed value launches, with accurate per-Mac status |
| Keep the Air offline past expiry, then deliver a removal followed by a stale install | No expired install and no revival of the removed grant |
| Simulate Claude 401, rate limits and timeouts | Only 401 disables that selection. No fallback to another account |
| Inspect relay storage, telemetry and child launches | No plaintext values outside the intended protected store and authorized process |
