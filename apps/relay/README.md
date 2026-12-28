# Passkeys and automatic delivery for Limit Lifeboat Dev

This opt-in preview connects your Macs through one private relay. A
passkey signs each installation into a Lifeboat account. Pairing and
per-token approvals happen separately. The Air can receive a named
Claude Code setup token without a saved Claude account on the Air.
The preview supports an explicitly selected, isolated Claude Code prompt.
It leaves normal Claude logins, interactive sessions, refresh tokens,
usage tracking, bb and the command-line switcher alone.

The distribution app and ordinary development packages have no relay
configured. This service runs independently of the static site. There is
no hosted service, password recovery or administrator reset flow.

## Run the sample

Use Node 24 and npm. From the repository root, start a loopback relay.

```sh
npm ci --prefix apps/relay --ignore-scripts
npm test --prefix apps/relay
npm start --prefix apps/relay
```

In another terminal build the sample app.

```sh
LIFEBOAT_RELAY_ORIGIN=http://localhost:8787 apps/macos/scripts/package-app.sh
open "apps/macos/dist/Limit Lifeboat.app"
```

Localhost on different Macs refers to different computers. For two Macs
use one private HTTPS origin reachable by both, or forward the same
loopback port over a trusted tunnel for samples. Use that exact origin in
both packages. The sign-in page uses the system default browser, which
must support parsing WebAuthn request options from JSON.

For [1Password](https://support.1password.com/save-use-passkeys/), unlock
its browser extension before clicking the matching-code button. Enable
both passkey offers under **Settings → Autofill & save**. Save a new
Lifeboat item in a vault available on both Macs. Local samples use
`localhost`, so choose the Lifeboat item on the second Mac.

1. A relay-configured development build opens **Settings → Trusted Macs**.
   Use **Online sharing** for passkey sign-in and automatic delivery.
   Create an account on the first Mac. Compare the sign-in code in the
   browser with the one in Settings before approving. On each additional
   Mac, choose **Sign in with a passkey** and select the same passkey.
   If several items appear, match the eight characters after “Lifeboat”
   to the **Account ID** on the signed-in Mac. A rejected sign-in can be
   retried while the code is visible. If the browser loses the result,
   check **Trusted Macs** before starting again. Each request lasts
   five minutes. Keep access to the passkey.
2. On one Mac choose **Pair** next to the other Mac's identifier.
   Accept on the other Mac and compare all six groups on both screens.
   Confirm on both within ten minutes. Cancel if anything differs.
3. Save a named sample on the issuer. Offer it to one paired Mac.
   Accept on the recipient, then choose **Send** on the issuer.
   The recipient approves future replacements for that source too.
4. Use **Replace** to review all approved destinations and send one
   replacement to each. Remove access first to exclude a Mac. A newly
   approved destination invalidates an older confirmation.
5. Leave the app running and the Mac unlocked for delivery. The issuer
   can disconnect once **Waiting for Mac** appears. **Delivered** requires
   the recipient's encrypted receipt. Delivery can resume after restart.
   **Remove access** sends a separate removal. A lost or offline Mac may
   still hold the token. [Revoke it with the provider if needed](../macos/Experiments/ClaudeSetupToken/TRUSTED-DEVICES.md#replacement-loss-and-recovery).

## Configuration and limits

- The server listens on 127.0.0.1 and `PORT` (default 8787). The default
  `RELAY_ORIGIN` is `http://localhost:8787`. For HTTPS set the canonical
  origin without a path or trailing slash, terminate TLS at a trusted
  private reverse proxy and preserve the Host and Origin headers. Use a
  dedicated host, restrict ingress, and disable request/response logging.
  The configured hostname is the passkey relying party. Changing the
  origin also selects a separate local vault.
- Use one server process with persistent, permission-restricted local
  storage. The default database directory is `.relay-data` under the
  service working directory. Set `RELAY_DATA` to override it. SQLite
  stores public passkey and device credentials, identifiers, timestamps,
  challenges, pairing metadata and encrypted packets. Traffic patterns
  are visible. Protect the database and its backups.
- Registration is open to callers with access to the service. A shared
  600-request/minute limit and bounded mailboxes are development limits.
  Keep it off the public internet. One discoverable passkey represents
  an account. Requests require an installation signature and a new nonce.
  Reauthenticate with the same passkey after 90 days. Signing out pauses
  delivery and retains local state. It does not revoke Claude credentials.
- Each Mac pins separate keys after mutual confirmation. Labels, grants,
  revisions, setup tokens and receipts are encrypted between paired Macs.
  Initial offers last ten minutes. Approved installs expire in seven days.
  Missing confirmation requires fresh approval to resend an expired install.
  Pending removals renew until confirmed. The relay can delay or drop
  packets. It cannot attest that the recipient erased every copy.
- The app stores an authenticated, encrypted snapshot under its development
  Application Support directory. A single Keychain compare-and-swap
  publishes each new snapshot ID and key together. Crashes may leave
  orphan ciphertext. If the current file is missing or invalid the client
  stops. The preview caps snapshots at 8.3 MB and retains removal markers.
  Manual LL1 codes and vaults stay separate.
- Samples are the default even with a provisioned group. Private mode
  additionally requires `LIFEBOAT_RELAY_PRIVATE=1`, HTTPS and a
  [signed development profile](../macos/Experiments/ClaudeSetupToken/TRUSTED-DEVICES.md).
  It requires local authentication before sending, replacing or running a
  token. Keep private mode off during [rollout checks](../macos/Experiments/ClaudeSetupToken/AUTOMATIC-DELIVERY.md#rollout-checks).
  No passkey or browser can recover a lost vault.

## Reproduce the integration test

After installing the relay dependencies run this on macOS.

```sh
REQUIRE_RELAY_TEST=1 swift test --package-path apps/macos --disable-keychain --filter DeliveryTests
```

The Swift integration test starts an ephemeral loopback server and uses
a disposable software authenticator with real WebAuthn verification.
It exercises three independent installations, delayed delivery, a lost
response, a failed storage commit, replacement and removal. It uses
sample tokens, in-memory Keychain substitutes and no Claude requests.
The test does not drive a system passkey sheet or verify physical devices.
