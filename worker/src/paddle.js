/**
 * Paddle Billing helpers: webhook signature verification and price mapping.
 *
 * Paddle sends `Paddle-Signature: ts=<unix seconds>;h1=<hex hmac>`.
 * The HMAC-SHA256 is computed over `${ts}:${rawRequestBody}` with the
 * notification secret. Reject stale timestamps to stop replays.
 */

const DEFAULT_TOLERANCE_SECONDS = 5;

export async function verifyPaddleSignature(
  rawBody,
  signatureHeader,
  secret,
  options = {}
) {
  const { now = Date.now(), toleranceSeconds = DEFAULT_TOLERANCE_SECONDS } = options;

  if (!secret) return { valid: false, reason: 'Missing webhook secret' };
  if (!signatureHeader) return { valid: false, reason: 'Missing Paddle-Signature header' };
  if (typeof rawBody !== 'string') return { valid: false, reason: 'Missing raw body' };

  const parts = {};
  for (const piece of signatureHeader.split(';')) {
    const eq = piece.indexOf('=');
    if (eq === -1) continue;
    parts[piece.slice(0, eq).trim()] = piece.slice(eq + 1).trim();
  }

  const ts = Number(parts.ts);
  const h1 = parts.h1;
  if (!Number.isFinite(ts) || !h1) {
    return { valid: false, reason: 'Malformed Paddle-Signature header' };
  }

  const ageSeconds = Math.abs(now / 1000 - ts);
  if (ageSeconds > toleranceSeconds) {
    return { valid: false, reason: 'Stale webhook timestamp' };
  }

  const key = await crypto.subtle.importKey(
    'raw',
    new TextEncoder().encode(secret),
    { name: 'HMAC', hash: 'SHA-256' },
    false,
    ['sign']
  );
  const digest = await crypto.subtle.sign(
    'HMAC',
    key,
    new TextEncoder().encode(`${ts}:${rawBody}`)
  );
  const expected = bytesToHex(new Uint8Array(digest));

  return constantTimeEqual(expected, h1.toLowerCase())
    ? { valid: true, timestamp: ts }
    : { valid: false, reason: 'Invalid webhook signature' };
}

export function planForPriceId(priceId, env) {
  if (!priceId) return null;
  if (env.PRICE_ID_LIFETIME && priceId === env.PRICE_ID_LIFETIME) return 'lifetime';
  if (env.PRICE_ID_PRO && priceId === env.PRICE_ID_PRO) return 'pro';
  return null;
}

/**
 * Decide the plan from the transaction's price IDs. The client cannot choose
 * its own tier: only the price ID configured in the Worker counts.
 */
export function planForTransaction(transaction, env) {
  const items = Array.isArray(transaction && transaction.items) ? transaction.items : [];
  const plans = [];
  for (const item of items) {
    const priceId = (item && item.price && item.price.id) || (item && item.price_id);
    const plan = planForPriceId(priceId, env);
    if (plan) plans.push(plan);
  }
  if (plans.includes('lifetime')) return 'lifetime';
  return plans[0] || null;
}

/** Paddle transaction objects carry `customer_id`, not the email. */
export async function fetchPaddleCustomerEmail(env, customerId, customData) {
  // Prefer the customer record Paddle verified. custom_data is client-supplied,
  // so it is only a fallback for local tests without an API key.
  if (customerId && env.PADDLE_API_KEY) {
    const base =
      env.PADDLE_ENV === 'production'
        ? 'https://api.paddle.com'
        : 'https://sandbox-api.paddle.com';
    const response = await fetch(
      `${base}/customers/${encodeURIComponent(customerId)}`,
      {
        headers: {
          Authorization: `Bearer ${env.PADDLE_API_KEY}`,
          'Content-Type': 'application/json',
        },
      }
    );
    if (!response.ok) {
      const text = await response.text();
      throw new Error(`Paddle customer API ${response.status}: ${text.slice(0, 200)}`);
    }
    const body = await response.json();
    const email = body && body.data && body.data.email;
    if (typeof email === 'string' && email.includes('@')) return email;
  }

  const supplied = customData && typeof customData.email === 'string' ? customData.email.trim() : '';
  return supplied && supplied.includes('@') ? supplied : null;
}

export function transactionId(transaction) {
  return (transaction && (transaction.id || transaction.transaction_id)) || null;
}

function bytesToHex(bytes) {
  let hex = '';
  for (let i = 0; i < bytes.length; i++) hex += bytes[i].toString(16).padStart(2, '0');
  return hex;
}

function constantTimeEqual(a, b) {
  if (typeof a !== 'string' || typeof b !== 'string' || a.length !== b.length) return false;
  let diff = 0;
  for (let i = 0; i < a.length; i++) diff |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return diff === 0;
}
