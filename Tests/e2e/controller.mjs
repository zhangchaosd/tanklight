// A small HomeKit controller for tests. No dependencies: SRP is done with BigInt, the rest with
// node:crypto, so it shares no code with the app it is testing.
import crypto from 'node:crypto';
import net from 'node:net';

const N = BigInt('0x' + `
FFFFFFFFFFFFFFFFC90FDAA22168C234C4C6628B80DC1CD129024E088A67CC74020BBEA63B139B22514A08798E3404DD
EF9519B3CD3A431B302B0A6DF25F14374FE1356D6D51C245E485B576625E7EC6F44C42E9A637ED6B0BFF5CB6F406B7ED
EE386BFB5A899FA5AE9F24117C4B1FE649286651ECE45B3DC2007CB8A163BF0598DA48361C55D39A69163FA8FD24CF5F
83655D23DCA3AD961C62F356208552BB9ED529077096966D670C354E4ABC9804F1746C08CA18217C32905E462E36CE3B
E39E772C180E86039B2783A2EC07A28FB5C55DF06F4C52C9DE2BCBF6955817183995497CEA956AE515D2261898FA0510
15728E5A8AAAC42DAD33170D04507A33A85521ABDF1CBA64ECFB850458DBEF0A8AEA71575D060C7DB3970F85A6E1E4C7
ABF5AE8CDB0933D71E8C94E04A25619DCEE3D2261AD2EE6BF12FFA06D98A0864D87602733EC86A64521F2B18177B200C
BBE117577A615D6C770988C0BAD946E208E24FA074E5AB3143DB5BFCE0FD108E4B82D120A93AD2CAFFFFFFFFFFFFFFFF`
  .replace(/\s/g, ''));
const G = 5n;

const sha512 = (...parts) => crypto.createHash('sha512').update(Buffer.concat(parts.map((p) => Buffer.from(p)))).digest();
const toInt = (buffer) => BigInt('0x' + buffer.toString('hex'));
const toBytes = (n, size = 384) => Buffer.from(n.toString(16).padStart(size * 2, '0'), 'hex');
const hkdf = (secret, salt, info) => Buffer.from(crypto.hkdfSync('sha512', secret, salt, info, 32));

function modpow(base, exponent) {
  let result = 1n;
  for (base %= N; exponent > 0n; exponent >>= 1n, base = (base * base) % N) if (exponent & 1n) result = (result * base) % N;
  return result;
}

const nonce = (value) => {
  const n = Buffer.alloc(12);
  if (typeof value === 'string') n.write(value, 4); else n.writeBigUInt64LE(BigInt(value), 4);
  return n;
};
function seal(key, n, data, aad) {
  const c = crypto.createCipheriv('chacha20-poly1305', key, nonce(n), { authTagLength: 16 });
  if (aad) c.setAAD(aad, { plaintextLength: data.length });
  return Buffer.concat([c.update(data), c.final(), c.getAuthTag()]);
}
function open(key, n, box, aad) {
  const d = crypto.createDecipheriv('chacha20-poly1305', key, nonce(n), { authTagLength: 16 });
  if (aad) d.setAAD(aad, { plaintextLength: box.length - 16 });
  d.setAuthTag(box.subarray(-16));
  return Buffer.concat([d.update(box.subarray(0, -16)), d.final()]);
}

// Raw 32-byte keys to and from node's key objects.
const PREFIX = { ed25519: '302a300506032b6570032100', x25519: '302a300506032b656e032100' };
const publicKey = (type, raw) => crypto.createPublicKey({ key: Buffer.concat([Buffer.from(PREFIX[type], 'hex'), raw]), format: 'der', type: 'spki' });
const rawKey = (key) => key.export({ format: 'der', type: 'spki' }).subarray(-32);

export function encodeTLV(items) {
  const out = [];
  for (const [tag, value] of items) {
    let rest = Buffer.from(value);
    do { const part = rest.subarray(0, 255); out.push(Buffer.from([tag, part.length]), part); rest = rest.subarray(255); } while (rest.length);
  }
  return Buffer.concat(out);
}
export function decodeTLV(buffer) {
  const items = [];
  for (let i = 0, continued = false; i < buffer.length;) {
    const tag = buffer[i], length = buffer[i + 1], value = buffer.subarray(i + 2, i + 2 + length);
    if (continued && items.at(-1)[0] === tag) items.at(-1)[1] = Buffer.concat([items.at(-1)[1], value]); else items.push([tag, value]);
    continued = length === 255; i += 2 + length;
  }
  return items;
}
const TAG = { method: 0, id: 1, salt: 2, publicKey: 3, proof: 4, encrypted: 5, state: 6, error: 7, signature: 10, permissions: 11, separator: 255 };
const field = (items, tag) => items.find(([t]) => t === TAG[tag])?.[1];

export class Connection {
  constructor(port, host = '127.0.0.1') {
    this.buffer = Buffer.alloc(0); this.cipher = Buffer.alloc(0); this.waiting = []; this.events = []; this.closed = false;
    this.closing = new Promise((resolve) => { this.onClose = resolve; });
    this.socket = net.connect(port, host);
    this.socket.on('data', (d) => this.received(d));
    this.socket.on('error', () => {});
    this.socket.on('close', () => { this.closed = true; this.onClose(); this.waiting.splice(0).forEach((w) => w.reject(new Error('connection closed'))); });
  }

  received(data) {
    if (this.keys) {
      this.cipher = Buffer.concat([this.cipher, data]);
      while (this.cipher.length >= 2) {
        const length = this.cipher.readUInt16LE(0);
        if (this.cipher.length < 2 + length + 16) break;
        const plain = open(this.keys.read, this.keys.reads++, this.cipher.subarray(2, 2 + length + 16), this.cipher.subarray(0, 2));
        this.cipher = this.cipher.subarray(2 + length + 16);
        this.buffer = Buffer.concat([this.buffer, plain]);
      }
    } else this.buffer = Buffer.concat([this.buffer, data]);
    for (let message; (message = this.nextMessage());) {
      if (message.protocol.startsWith('EVENT')) this.events.push(...JSON.parse(message.body).characteristics);
      else this.waiting.shift()?.resolve(message);
    }
  }

  nextMessage() {
    const end = this.buffer.indexOf('\r\n\r\n');
    if (end < 0) return null;
    const [first, ...lines] = this.buffer.subarray(0, end).toString().split('\r\n');
    const headers = Object.fromEntries(lines.map((l) => [l.slice(0, l.indexOf(':')).toLowerCase(), l.slice(l.indexOf(':') + 1).trim()]));
    let body, rest = this.buffer.subarray(end + 4);
    if (headers['transfer-encoding'] === 'chunked') {
      const parts = [];
      for (;;) {
        const eol = rest.indexOf('\r\n'); if (eol < 0) return null;
        const size = parseInt(rest.subarray(0, eol).toString(), 16);
        if (rest.length < eol + 2 + size + 2) return null;
        parts.push(rest.subarray(eol + 2, eol + 2 + size)); rest = rest.subarray(eol + 2 + size + 2);
        if (size === 0) break;
      }
      body = Buffer.concat(parts);
    } else {
      const length = Number(headers['content-length'] ?? 0);
      if (rest.length < length) return null;
      body = rest.subarray(0, length); rest = rest.subarray(length);
    }
    this.buffer = Buffer.from(rest);
    const [protocol, status] = first.split(' ');
    return { protocol, status: Number(status), headers, body: Buffer.from(body) };
  }

  encode(method, path, body, type) {
    const head = `${method} ${path} HTTP/1.1\r\nHost: test\r\n` + (body ? `Content-Length: ${body.length}\r\nContent-Type: ${type}\r\n` : '') + '\r\n';
    const plain = Buffer.concat([Buffer.from(head), body ?? Buffer.alloc(0)]);
    if (!this.keys) return plain;
    const frames = [];
    for (let i = 0; i < plain.length; i += 1024) {
      const chunk = plain.subarray(i, i + 1024), length = Buffer.alloc(2); length.writeUInt16LE(chunk.length);
      frames.push(length, seal(this.keys.write, this.keys.writes++, chunk, length));
    }
    return Buffer.concat(frames);
  }

  /** `slice` sends the request in pieces of that many bytes. */
  request(method, path, body, type = 'application/hap+json', slice = 0) {
    const reply = new Promise((resolve, reject) => {
      const timer = setTimeout(() => reject(new Error(`no answer to ${method} ${path}`)), 8000);
      this.waiting.push({ resolve: (m) => { clearTimeout(timer); resolve(m); }, reject: (e) => { clearTimeout(timer); reject(e); } });
    });
    const bytes = this.encode(method, path, body && Buffer.from(body), type);
    if (!slice) this.socket.write(bytes);
    else (async () => { for (let i = 0; i < bytes.length; i += slice) { this.socket.write(bytes.subarray(i, i + slice)); await new Promise((r) => setTimeout(r, 1)); } })();
    return reply;
  }

  async tlv(path, items) {
    const reply = await this.request('POST', path, encodeTLV(items), 'application/pairing+tlv8');
    const answer = reply.headers['content-type'] === 'application/pairing+tlv8' ? decodeTLV(reply.body) : [];
    answer.status = reply.status;
    return answer;
  }

  async json(method, path, object, slice) {
    const reply = await this.request(method, path, object && JSON.stringify(object), undefined, slice);
    return { status: reply.status, body: reply.body.length ? JSON.parse(reply.body) : null };
  }

  close() { this.socket.destroy(); }
}

/** A phone or hub with its own long-term key. */
export class Controller {
  constructor(id = crypto.randomUUID()) {
    this.id = id;
    ({ privateKey: this.privateKey, publicKey: this.publicKey } = crypto.generateKeyPairSync('ed25519'));
  }
  get rawPublicKey() { return rawKey(this.publicKey); }

  /** Returns 'paired' or `M<n> error <code>`. */
  async pair(connection, setupCode) {
    const failure = (items, state) => (field(items, 'error') ? `M${state} error ${field(items, 'error')[0]}` : null);
    const m2 = await connection.tlv('/pair-setup', [[TAG.state, [1]], [TAG.method, [0]]]);
    if (failure(m2, 2)) return failure(m2, 2);

    const salt = field(m2, 'salt'), B = field(m2, 'publicKey');
    const a = toInt(crypto.randomBytes(32)), A = toBytes(modpow(G, a));
    const x = toInt(sha512(salt, sha512(`Pair-Setup:${setupCode}`)));
    const u = toInt(sha512(A, toBytes(toInt(B)))), k = toInt(sha512(toBytes(N), toBytes(G)));
    const S = modpow(((toInt(B) - k * modpow(G, x)) % N + N) % N, a + u * x);
    const K = sha512(toBytes(S));
    const groupHash = sha512(toBytes(N)).map((byte, i) => byte ^ sha512([5])[i]);
    const proof = sha512(groupHash, sha512('Pair-Setup'), salt, A, B, K);
    const m4 = await connection.tlv('/pair-setup', [[TAG.state, [3]], [TAG.publicKey, A], [TAG.proof, proof]]);
    if (failure(m4, 4)) return failure(m4, 4);
    if (!field(m4, 'proof').equals(sha512(A, proof, K))) return 'M4 bad proof';

    const key = hkdf(K, 'Pair-Setup-Encrypt-Salt', 'Pair-Setup-Encrypt-Info');
    const signed = Buffer.concat([hkdf(K, 'Pair-Setup-Controller-Sign-Salt', 'Pair-Setup-Controller-Sign-Info'), Buffer.from(this.id), this.rawPublicKey]);
    const message = encodeTLV([[TAG.id, this.id], [TAG.publicKey, this.rawPublicKey], [TAG.signature, crypto.sign(null, signed, this.privateKey)]]);
    const m6 = await connection.tlv('/pair-setup', [[TAG.state, [5]], [TAG.encrypted, seal(key, 'PS-Msg05', message)]]);
    if (failure(m6, 6)) return failure(m6, 6);
    const reply = decodeTLV(open(key, 'PS-Msg06', field(m6, 'encrypted')));
    this.bridge = { id: field(reply, 'id').toString(), publicKey: field(reply, 'publicKey') };
    const check = Buffer.concat([hkdf(K, 'Pair-Setup-Accessory-Sign-Salt', 'Pair-Setup-Accessory-Sign-Info'), field(reply, 'id'), this.bridge.publicKey]);
    return crypto.verify(null, check, publicKey('ed25519', this.bridge.publicKey), field(reply, 'signature')) ? 'paired' : 'M6 bad signature';
  }

  /** Returns 'verified' or the error; afterwards the connection is encrypted. */
  async verify(connection) {
    const mine = crypto.generateKeyPairSync('x25519'), myKey = rawKey(mine.publicKey);
    const m2 = await connection.tlv('/pair-verify', [[TAG.state, [1]], [TAG.publicKey, myKey]]);
    if (field(m2, 'error')) return `M2 error ${field(m2, 'error')[0]}`;
    const theirKey = field(m2, 'publicKey');
    const secret = crypto.diffieHellman({ privateKey: mine.privateKey, publicKey: publicKey('x25519', theirKey) });
    const key = hkdf(secret, 'Pair-Verify-Encrypt-Salt', 'Pair-Verify-Encrypt-Info');
    const proof = decodeTLV(open(key, 'PV-Msg02', field(m2, 'encrypted')));
    const signedByBridge = Buffer.concat([theirKey, field(proof, 'id'), myKey]);
    if (this.bridge && !crypto.verify(null, signedByBridge, publicKey('ed25519', this.bridge.publicKey), field(proof, 'signature'))) return 'M2 bad signature';
    const signature = crypto.sign(null, Buffer.concat([myKey, Buffer.from(this.id), theirKey]), this.privateKey);
    const m4 = await connection.tlv('/pair-verify', [[TAG.state, [3]], [TAG.encrypted, seal(key, 'PV-Msg03', encodeTLV([[TAG.id, this.id], [TAG.signature, signature]]))]]);
    if (field(m4, 'error')) return `M4 error ${field(m4, 'error')[0]}`;
    connection.keys = {
      read: hkdf(secret, 'Control-Salt', 'Control-Read-Encryption-Key'), reads: 0,
      write: hkdf(secret, 'Control-Salt', 'Control-Write-Encryption-Key'), writes: 0,
    };
    return 'verified';
  }

  async connect(port, host) {
    const connection = new Connection(port, host);
    const result = await this.verify(connection);
    if (result !== 'verified') throw new Error(result);
    return connection;
  }
}

const pairingResult = (items) => (items.status !== 200 ? `http ${items.status}` : field(items, 'error') ? `error ${field(items, 'error')[0]}` : 'ok');
export const pairings = {
  add: async (c, other, admin) => pairingResult(await c.tlv('/pairings', [[TAG.state, [1]], [TAG.method, [3]], [TAG.id, other.id], [TAG.publicKey, other.rawPublicKey], [TAG.permissions, [admin ? 1 : 0]]])),
  remove: async (c, other) => pairingResult(await c.tlv('/pairings', [[TAG.state, [1]], [TAG.method, [4]], [TAG.id, other.id]])),
  list: async (c) => {
    const items = await c.tlv('/pairings', [[TAG.state, [1]], [TAG.method, [5]]]);
    if (pairingResult(items) !== 'ok') return pairingResult(items);
    return items.filter(([t]) => t === TAG.id).map(([, id], i) => ({ id: id.toString(), admin: items.filter(([t]) => t === TAG.permissions)[i][1][0] === 1 }));
  },
};
