// Local WebAuthn fixture. Build and sign responses with a disposable key.
// Only imported by tests. The normal server performs every verification.
import { randomBytes, generateKeyPairSync, createHash, sign } from 'node:crypto';
import { isoCBOR } from '@simplewebauthn/server/helpers';

const encode = data => Buffer.from(data).toString('base64url');
const hash = bytes => createHash('sha256').update(bytes).digest();

export function authenticator() {
  const { publicKey, privateKey } = generateKeyPairSync('ec', { namedCurve: 'prime256v1' });
  const { x, y } = publicKey.export({ format: 'jwk' });
  const pk = isoCBOR.encode(new Map([[1, 2], [3, -7], [-1, 1],
    [-2, Buffer.from(x, 'base64url')], [-3, Buffer.from(y, 'base64url')]]));
  const id = randomBytes(32);
  let userHandle;
  return (options, origin, verified = true) => {
    const create = !!options.user;
    const rpID = create ? options.rp.id : options.rpId;
    const client = Buffer.from(JSON.stringify({
      type: create ? 'webauthn.create' : 'webauthn.get', challenge: options.challenge, origin,
    }));
    const authData = Buffer.concat([hash(rpID), Buffer.from([(create ? 0x41 : 1) | (verified ? 4 : 0), 0, 0, 0, 0])]);
    const response = { clientDataJSON: encode(client) };
    if (create) {
      userHandle = options.user.id;
      response.attestationObject = encode(isoCBOR.encode(new Map([
        ['fmt', 'none'], ['attStmt', new Map()],
        ['authData', Buffer.concat([authData, Buffer.alloc(17), Buffer.from([id.length]), id, pk])],
      ])));
    } else {
      response.userHandle = userHandle;
      response.authenticatorData = encode(authData);
      response.signature = encode(sign('sha256', Buffer.concat([authData, hash(client)]), privateKey));
    }
    return { id: encode(id), rawId: encode(id), type: 'public-key', response, clientExtensionResults: {} };
  };
}
