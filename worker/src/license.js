/**
 * Ed25519 license tokens for MacClosedAwake.
 *
 * Wire format (unchanged from 1.x):
 *   MCA-<base64url(payload JSON)>.<base64url(signature)>
 *
 * The signature covers the base64url payload text exactly as it appears in
 * the token. The app verifies it offline with the embedded public key.
 *
 * This module is pure Web Crypto so the same code runs in Cloudflare Workers
 * and in Node's `node --test` runner.
 */

export const PRODUCT = 'mac-closed-awake';
export const PLANS = ['pro', 'lifetime'];
// 1.x keys used these tiers; accept them so grandfathered buyers still pass
// /verify. New keys are only minted as pro or lifetime.
export const LEGACY_PLANS = ['monthly', 'updates'];

const DAY_MS = 24 * 60 * 60 * 1000;
export const PRO_UPDATE_WINDOW_MS = 365 * DAY_MS;

/** SubjectPublicKeyInfo DER, base64. Must match the app's embedded key. */
export const PUBLIC_KEY_DER =
  'MCowBQYDK2VwAyEARr42v/j7dceTMOv23k5KWi8cxabqAEZqpKMZa1LyG4Y=';

export const PUBLIC_KEY_PEM =
  '-----BEGIN PUBLIC KEY-----\n' + PUBLIC_KEY_DER + '\n-----END PUBLIC KEY-----';

export class LicenseError extends Error {
  constructor(message) {
    super(message);
    this.name = 'LicenseError';
  }
}

function bytesToBase64(bytes) {
  let binary = '';
  for (let i = 0; i < bytes.length; i++) binary += String.fromCharCode(bytes[i]);
  return btoa(binary);
}

function base64ToBytes(text) {
  const binary = atob(text);
  const bytes = new Uint8Array(binary.length);
  for (let i = 0; i < binary.length; i++) bytes[i] = binary.charCodeAt(i);
  return bytes;
}

export function base64UrlEncode(bytes) {
  return bytesToBase64(bytes).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/g, '');
}

export function base64UrlDecode(text) {
  const padded = text.replace(/-/g, '+').replace(/_/g, '/');
  return base64ToBytes(padded + '='.repeat((4 - (padded.length % 4)) % 4));
}

/** Accepts a PKCS8 PEM (headers optional) and returns DER bytes. */
export function pemToDer(pem) {
  const text = String(pem).replace(/\\n/g, '\n');
  const body = text
    .replace(/-----BEGIN [^-]+-----/g, '')
    .replace(/-----END [^-]+-----/g, '')
    .replace(/\s+/g, '');
  if (!body) throw new LicenseError('Empty private key');
  return base64ToBytes(body);
}

/** Accepts a SPKI PEM (headers optional) and returns DER bytes. */
export function publicPemToDer(pem) {
  return pemToDer(pem);
}

async function importPrivateKey(privateKeyPem) {
  return crypto.subtle.importKey(
    'pkcs8',
    pemToDer(privateKeyPem),
    { name: 'Ed25519' },
    false,
    ['sign']
  );
}

async function importPublicKey(publicKeyPem) {
  return crypto.subtle.importKey(
    'spki',
    publicPemToDer(publicKeyPem),
    { name: 'Ed25519' },
    true,
    ['verify']
  );
}

/**
 * Build the payload for a plan. Pro includes 12 months of updates from issue;
 * Lifetime includes updates forever (`updates_until` is null).
 */
export function buildPayload({ email, plan, issuedAt = Date.now(), seq = 0, product = PRODUCT }) {
  if (!email || typeof email !== 'string' || !email.includes('@')) {
    throw new LicenseError('A valid email is required');
  }
  if (!PLANS.includes(plan)) {
    throw new LicenseError(`Unknown plan: ${plan}`);
  }
  const updatesUntil = plan === 'pro' ? issuedAt + PRO_UPDATE_WINDOW_MS : null;
  return {
    v: 1,
    product,
    plan,
    // 1.x apps only know `tier` and `ts`; keep both so old builds accept new keys.
    tier: plan,
    email,
    issued_at: issuedAt,
    updates_until: updatesUntil,
    ts: issuedAt,
    seq,
  };
}

/** Sign a payload object and return the full MCA- token. */
export async function signPayload(privateKeyPem, payload) {
  const key = await importPrivateKey(privateKeyPem);
  const payloadText = JSON.stringify(payload);
  const payloadB64 = base64UrlEncode(new TextEncoder().encode(payloadText));
  const signature = await crypto.subtle.sign(
    'Ed25519',
    key,
    new TextEncoder().encode(payloadB64)
  );
  return `MCA-${payloadB64}.${base64UrlEncode(new Uint8Array(signature))}`;
}

/** Mint a license for a buyer. */
export async function mintLicense(privateKeyPem, options) {
  const payload = buildPayload(options);
  const licenseKey = await signPayload(privateKeyPem, payload);
  return { licenseKey, payload };
}

/**
 * Verify a token.
 *
 * `graceDays` extends the updates window for offline clock skew; feature
 * access is never revoked by an expired updates window.
 */
export async function verifyLicense(code, options = {}) {
  const {
    publicKeyPem = PUBLIC_KEY_PEM,
    now = Date.now(),
    graceDays = 0,
  } = options;

  try {
    if (!code || typeof code !== 'string') {
      return { valid: false, reason: 'Missing license code' };
    }
    const trimmed = code.trim();
    if (!trimmed.startsWith('MCA-')) {
      return { valid: false, reason: 'Invalid license format' };
    }

    const body = trimmed.slice(4);
    const dot = body.indexOf('.');
    if (dot === -1) return { valid: false, reason: 'Invalid license format' };

    const payloadB64 = body.slice(0, dot);
    const signatureB64 = body.slice(dot + 1);
    if (!payloadB64 || !signatureB64) {
      return { valid: false, reason: 'Invalid license format' };
    }

    const publicKey = await importPublicKey(publicKeyPem);
    const signature = base64UrlDecode(signatureB64);
    const signedBytes = new TextEncoder().encode(payloadB64);
    const ok = await crypto.subtle.verify('Ed25519', publicKey, signature, signedBytes);
    if (!ok) return { valid: false, reason: 'Invalid signature' };

    let payload;
    try {
      payload = JSON.parse(new TextDecoder().decode(base64UrlDecode(payloadB64)));
    } catch {
      return { valid: false, reason: 'Malformed payload' };
    }

    if (!payload || typeof payload !== 'object') {
      return { valid: false, reason: 'Malformed payload' };
    }

    const email = typeof payload.email === 'string' ? payload.email : '';
    const plan = payload.plan || payload.tier;
    if (!email || !email.includes('@') || !plan) {
      return { valid: false, reason: 'Missing email or plan in payload' };
    }
    if (!PLANS.includes(plan)) {
      if (!LEGACY_PLANS.includes(plan)) {
        return { valid: false, reason: `Unknown plan: ${plan}` };
      }
    }

    const issuedAt = numberOrNull(payload.issued_at ?? payload.ts);
    const updatesUntil = numberOrNull(payload.updates_until);
    const updatesValid =
      plan === 'lifetime' ||
      updatesUntil === null ||
      now <= updatesUntil + graceDays * DAY_MS;

    return {
      valid: true,
      email,
      plan,
      tier: payload.tier || plan,
      issuedAt,
      updatesUntil,
      updatesValid,
      payload,
    };
  } catch (error) {
    return { valid: false, reason: error && error.message ? error.message : 'Verification failed' };
  }
}

function numberOrNull(value) {
  return typeof value === 'number' && Number.isFinite(value) && value > 0 ? value : null;
}
