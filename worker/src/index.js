/**
 * MacClosedAwake license fulfillment Worker.
 *
 * Routes:
 *   GET  /health                 → { ok, service, paddle_env, email_provider }
 *   GET  /verify?key=MCA-…       → verify a license token (public)
 *   POST /verify                 → { key } same check (public)
 *   POST /webhooks/paddle        → Paddle Billing webhook (transaction.completed)
 *   POST /admin/mint             → manual key mint, Authorization: Bearer ADMIN_TOKEN
 *   GET  /success                → small post-checkout page
 *
 * Secrets (wrangler secret put):
 *   MCA_PRIVATE_KEY            Ed25519 PKCS8 private key (PEM, newlines OK)
 *   PADDLE_WEBHOOK_SECRET      Paddle notification secret
 *   PADDLE_API_KEY             Paddle API key (to read the buyer email)
 *   ADMIN_TOKEN                shared secret for /admin/mint
 *   RESEND_API_KEY             when EMAIL_PROVIDER=resend
 *   POSTMARK_SERVER_TOKEN      when EMAIL_PROVIDER=postmark
 *
 * Vars (wrangler.jsonc):
 *   PADDLE_ENV, PRICE_ID_PRO, PRICE_ID_LIFETIME, EMAIL_PROVIDER, EMAIL_FROM
 *
 * The private key is never committed and never leaves the Worker.
 */
import { mintLicense, verifyLicense } from './license.js';
import {
  fetchPaddleCustomerEmail,
  planForTransaction,
  transactionId,
  verifyPaddleSignature,
} from './paddle.js';
import { sendLicenseEmail } from './email.js';

const CORS = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Methods': 'GET, POST, OPTIONS',
  'Access-Control-Allow-Headers': 'Content-Type, Authorization',
};

export default {
  async fetch(request, env) {
    const url = new URL(request.url);

    if (request.method === 'OPTIONS') {
      return new Response(null, { headers: CORS });
    }

    if (url.pathname === '/health' && request.method === 'GET') {
      return json({
        ok: true,
        service: 'mca-license',
        paddle_env: env.PADDLE_ENV || 'sandbox',
        email_provider: String(env.EMAIL_PROVIDER || 'none').toLowerCase(),
      });
    }

    if (url.pathname === '/verify') {
      const key =
        request.method === 'GET'
          ? url.searchParams.get('key')
          : (await safeJson(request))?.key;
      const result = await verifyLicense(key, { graceDays: 7 });
      return json(publicResult(result), result.valid ? 200 : 400);
    }

    if (url.pathname === '/webhooks/paddle' && request.method === 'POST') {
      return handlePaddleWebhook(request, env);
    }

    if (url.pathname === '/admin/mint' && request.method === 'POST') {
      return handleAdminMint(request, env);
    }

    if (url.pathname === '/success' && request.method === 'GET') {
      return new Response(successPage(), {
        headers: { 'Content-Type': 'text/html; charset=utf-8' },
      });
    }

    return json({ error: 'Not found' }, 404);
  },
};

async function handlePaddleWebhook(request, env) {
  if (!env.PADDLE_WEBHOOK_SECRET) {
    return json({ error: 'Worker missing PADDLE_WEBHOOK_SECRET' }, 500);
  }

  const rawBody = await request.text();
  const signature = request.headers.get('Paddle-Signature');
  const check = await verifyPaddleSignature(
    rawBody,
    signature,
    env.PADDLE_WEBHOOK_SECRET
  );
  if (!check.valid) {
    return json({ error: check.reason }, 401);
  }

  let event;
  try {
    event = JSON.parse(rawBody);
  } catch {
    return json({ error: 'Invalid JSON' }, 400);
  }

  if (event.event_type !== 'transaction.completed') {
    return json({ ok: true, ignored: event.event_type || 'unknown' });
  }

  const transaction = event.data || {};
  const plan = planForTransaction(transaction, env);
  if (!plan) {
    // A missed key = a paid customer with no license. Fail loudly so Paddle
    // retries after the owner fixes PRICE_ID_PRO / PRICE_ID_LIFETIME.
    console.error('[license] unknown price on transaction', transactionId(transaction));
    return json({ error: 'Unknown price ID — check PRICE_ID_PRO / PRICE_ID_LIFETIME' }, 500);
  }

  let email;
  try {
    email = await fetchPaddleCustomerEmail(env, transaction.customer_id, transaction.custom_data);
  } catch (error) {
    console.error('[license] customer lookup failed', error);
    return json({ error: 'Could not read the buyer email' }, 500);
  }
  if (!email) {
    return json({ error: 'No buyer email on the transaction' }, 500);
  }

  const id = transactionId(transaction) || event.event_id;
  if (!id) {
    return json({ error: 'Transaction has no id' }, 500);
  }

  try {
    const record = await getOrMint(env, `license:${id}`, { email, plan });
    if (!record.emailed) {
      const delivery = await sendLicenseEmail(env, {
        to: email,
        licenseKey: record.licenseKey,
        plan,
        updatesUntil: record.payload.updates_until,
        transactionId: id,
      });
      // With EMAIL_PROVIDER=none the run is deliberately skipped; leave the
      // record un-emailed so a manual retry can still send it later.
      if (!delivery.skipped) {
        record.emailed = true;
        await putRecord(env, `license:${id}`, record);
      }
    }
    return json({ ok: true, plan, email: maskEmail(email) });
  } catch (error) {
    console.error('[license] fulfillment failed', error);
    return json({ error: error.message || 'Fulfillment failed' }, 500);
  }
}

async function handleAdminMint(request, env) {
  if (!env.ADMIN_TOKEN) {
    return json({ error: 'Worker missing ADMIN_TOKEN' }, 503);
  }
  const auth = request.headers.get('Authorization') || '';
  if (auth !== `Bearer ${env.ADMIN_TOKEN}`) {
    return json({ error: 'Unauthorized' }, 401);
  }
  if (!env.MCA_PRIVATE_KEY) {
    return json({ error: 'Worker missing MCA_PRIVATE_KEY' }, 500);
  }

  const body = await safeJson(request);
  const email = body?.email;
  const plan = body?.plan || body?.tier;
  if (!email || !String(email).includes('@')) {
    return json({ error: 'Invalid email' }, 400);
  }
  if (plan !== 'pro' && plan !== 'lifetime') {
    return json({ error: 'plan must be "pro" or "lifetime"' }, 400);
  }

  try {
    const license = await mintLicense(env.MCA_PRIVATE_KEY, { email, plan });
    return json({
      licenseKey: license.licenseKey,
      email,
      plan,
      updates_until: license.payload.updates_until,
    });
  } catch (error) {
    return json({ error: error.message || 'Mint failed' }, 500);
  }
}

async function getOrMint(env, key, { email, plan }) {
  if (!env.MCA_PRIVATE_KEY) throw new Error('Worker missing MCA_PRIVATE_KEY');

  const existing = await getRecord(env, key);
  if (existing && existing.licenseKey) return existing;

  const license = await mintLicense(env.MCA_PRIVATE_KEY, { email, plan });
  const record = { ...license, emailed: false };
  await putRecord(env, key, record);
  return record;
}

async function getRecord(env, key) {
  if (!env.LICENSE_KV) return null;
  try {
    return await env.LICENSE_KV.get(key, 'json');
  } catch (error) {
    console.error('[license] KV read failed', error);
    return null;
  }
}

async function putRecord(env, key, record) {
  if (!env.LICENSE_KV) return;
  try {
    await env.LICENSE_KV.put(key, JSON.stringify(record), {
      expirationTtl: 60 * 60 * 24 * 90,
    });
  } catch (error) {
    console.error('[license] KV write failed', error);
  }
}

function publicResult(result) {
  if (!result.valid) return { valid: false, reason: result.reason };
  return {
    valid: true,
    email: result.email,
    plan: result.plan,
    issued_at: result.issuedAt,
    updates_until: result.updatesUntil,
    updates_valid: result.updatesValid,
  };
}

async function safeJson(request) {
  try {
    return await request.json();
  } catch {
    return null;
  }
}

function json(body, status = 200) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...CORS, 'Content-Type': 'application/json' },
  });
}

function maskEmail(email) {
  const [user, domain] = String(email).split('@');
  if (!domain) return '***';
  const visible = user.slice(0, 2);
  return `${visible}${'*'.repeat(Math.max(1, user.length - 2))}@${domain}`;
}

function successPage() {
  return `<!doctype html>
<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<meta name="robots" content="noindex"><title>Payment received — MacClosedAwake</title>
<style>body{margin:0;min-height:100vh;display:grid;place-items:center;background:#0d1b2a;color:#f5eeda;font-family:-apple-system,BlinkMacSystemFont,'Segoe UI',sans-serif}.c{max-width:480px;padding:32px;border:1px solid #1e3050;border-radius:18px;background:#162236}.p{color:#8a9ab0;font-size:14px;line-height:1.6}a{color:#3a8a8a}</style></head>
<body><div class="c"><h1>Payment received</h1><p class="p">Your license code is on its way to the email address used at checkout. Open MacClosedAwake → Settings → Licence, paste the code and press Activate.</p><p class="p">Nothing after a few minutes? Check spam, then <a href="https://github.com/onezion12344/mac-closed-awake/issues">open an issue</a> with your Paddle order number — never post the license code.</p></div></body></html>`;
}
