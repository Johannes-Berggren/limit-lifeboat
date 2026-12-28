const [action, flow] = location.hash.slice(1).split('/');
history.replaceState(null, '', '/');
const title = document.querySelector('h1');
const status = document.querySelector('#status');
const panel = document.querySelector('section');
const button = document.querySelector('button');
const expired = 'This request has expired or was replaced. Start again in Limit Lifeboat.';
const uncertain = 'The relay didn’t confirm the result. Check Trusted Macs in Limit Lifeboat. If you’re still signed out, cancel any pending sign-in and start again.';

function closePanel(message) {
  panel.hidden = true;
  status.textContent = message;
}

function base64url(buffer) {
  if (!buffer?.byteLength) throw new TypeError();
  const bytes = ArrayBuffer.isView(buffer)
    ? new Uint8Array(buffer.buffer, buffer.byteOffset, buffer.byteLength)
    : new Uint8Array(buffer);
  let binary = '';
  for (const byte of bytes) binary += String.fromCharCode(byte);
  return btoa(binary).replaceAll('+', '-').replaceAll('/', '_').replace(/=+$/, '');
}

// An extension can return a credential with no toJSON, or one that throws
// when called on its wrapper. Send only the fields the relay verifies.
function credentialJSON({ id, rawId, type, response }, create) {
  const fields = create ? ['clientDataJSON', 'attestationObject']
    : ['clientDataJSON', 'authenticatorData', 'signature', 'userHandle'];
  return {
    id, rawId: base64url(rawId), type,
    response: Object.fromEntries(fields.map(name => [name, base64url(response[name])])),
  };
}

async function post(path, body) {
  const response = await fetch('/v2/' + path, {
    method: 'POST', headers: { 'content-type': 'application/json' },
    body: JSON.stringify(body), credentials: 'omit', redirect: 'error',
  });
  if (!response.ok) throw new Error('Request failed', { cause: response.status });
  return response.json();
}

try {
  if (!flow || !['login', 'create'].includes(action)) throw new Error();
  const create = action === 'create';
  const started = performance.now();
  const { options, device, mode } = await post('options', { flow, action });
  const remaining = () => Math.floor(options.timeout - (performance.now() - started));
  const publicKey = create ? PublicKeyCredential.parseCreationOptionsFromJSON(options) :
    PublicKeyCredential.parseRequestOptionsFromJSON(options);
  title.textContent = create ? 'Create a Lifeboat account' : 'Sign in to Lifeboat';
  status.textContent = (mode === 'sample' ? 'Sample mode' : 'Private preview') + ' · Check this Mac’s sign-in code.'
    + (create ? '' : ' Choose the Lifeboat passkey you saved on your first Mac.');
  panel.hidden = false;
  document.querySelector('output').textContent = device.slice(0, 8) + ' · ' + flow.slice(0, 8);
  button.textContent = create ? 'Matches · Create passkey' : 'Matches · Sign in';
  let timer = setTimeout(() => closePanel(expired), remaining());
  button.onclick = async () => {
    const timeout = remaining();
    if (timeout <= 0) return closePanel(expired);
    button.disabled = true;
    let result;
    try {
      const request = { publicKey: { ...publicKey, timeout } };
      result = create ? await navigator.credentials.create(request) : await navigator.credentials.get(request);
      if (!result) throw new Error();
    } catch {
      if (remaining() <= 0) return closePanel(expired);
      status.textContent = 'The browser didn’t return a passkey. Unlock your password manager and try again.';
      button.disabled = false;
      return;
    }
    clearTimeout(timer);
    if (remaining() <= 0) return closePanel(expired);
    let response;
    try {
      response = credentialJSON(result, create);
    } catch {
      return closePanel('The passkey response was incomplete. Check your browser and password manager, then start again in Limit Lifeboat.');
    }
    try {
      const { verified } = await post('finish', { flow, response });
      if (!verified) throw new Error();
      title.textContent = 'Passkey verified';
      closePanel('Return to Limit Lifeboat on this Mac. You can close this tab.');
    } catch (error) {
      const code = error.cause;
      if (code === 410) return closePanel(expired);
      // Rejected assertions leave the challenge pending. Never replay an
      // assertion or ask for another passkey if the result was lost.
      if (!create && (code === 401 || code === 400)) {
        if (remaining() <= 0) return closePanel(expired);
        status.textContent = code === 401
          ? 'That passkey didn’t verify. Choose the same Lifeboat item you saved on your first Mac. Check the account name if several items appear.'
          : 'The relay couldn’t validate the passkey response. Unlock your password manager and approve the verification prompt again.';
        button.textContent = 'Matches · Try again';
        button.disabled = false;
        timer = setTimeout(() => closePanel(expired), remaining());
        return;
      }
      if (code === 400 || code === 401) return closePanel('The relay couldn’t verify the new passkey. Start account creation again in Limit Lifeboat.');
      if (code === 403) return closePanel('The relay refused this request. Start again in Limit Lifeboat using the account for this Mac.');
      if (code === 429) return closePanel('The relay is busy. Wait a minute, then start again in Limit Lifeboat.');
      closePanel(uncertain);
    }
  };
} catch (error) {
  closePanel(error.cause === 410 ? expired :
    'Start sign-in from Limit Lifeboat on this Mac using a browser that supports passkeys.');
}
