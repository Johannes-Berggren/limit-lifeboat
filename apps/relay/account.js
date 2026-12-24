const [action, flow] = location.hash.slice(1).split('/');
history.replaceState(null, '', '/');
const title = document.querySelector('h1');
const status = document.querySelector('#status');
const panel = document.querySelector('section');
const button = document.querySelector('button');

async function post(path, body) {
  const response = await fetch('/v2/' + path, {
    method: 'POST', headers: { 'content-type': 'application/json' },
    body: JSON.stringify(body), credentials: 'omit', redirect: 'error',
  });
  if (!response.ok) throw new Error();
  return response.json();
}

try {
  if (!flow || !['login', 'create'].includes(action)) throw new Error();
  const create = action === 'create';
  const { options, device, mode } = await post('options', { flow, action });
  const publicKey = create ? PublicKeyCredential.parseCreationOptionsFromJSON(options) :
    PublicKeyCredential.parseRequestOptionsFromJSON(options);
  title.textContent = create ? 'Create a Lifeboat account' : 'Sign in to Lifeboat';
  status.textContent = mode === 'sample' ? 'Sample mode · Check this Mac’s sign-in code.' : 'Private preview · Check this Mac’s sign-in code.';
  panel.hidden = false;
  document.querySelector('output').textContent = device.slice(0, 8) + ' · ' + flow.slice(0, 8);
  button.textContent = create ? 'Matches · Create passkey' : 'Matches · Sign in';
  button.onclick = async () => {
    button.disabled = true;
    try {
      const result = create ? await navigator.credentials.create({ publicKey }) :
        await navigator.credentials.get({ publicKey });
      const { verified } = await post('finish', { flow, response: result.toJSON() });
      if (!verified) throw new Error();
      title.textContent = 'Passkey verified';
      status.textContent = 'Return to Limit Lifeboat on this Mac. You can close this tab.';
      panel.hidden = true;
    } catch {
      status.textContent = 'Couldn’t verify this passkey. Try again or start a new request in Limit Lifeboat.';
      button.disabled = false;
    }
  };
} catch {
  status.textContent = 'Start sign-in from Limit Lifeboat on this Mac using a browser that supports passkeys.';
}
