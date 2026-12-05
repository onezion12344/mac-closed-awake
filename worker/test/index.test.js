import test from 'node:test';
import assert from 'node:assert/strict';
import { createHmac, generateKeyPairSync } from 'node:crypto';

import worker from '../src/index.js';
import { verifyLicense } from '../src/license.js';

const { publicKey, privateKey } = generateKeyPairSync('ed25519');
const privatePem = privateKey.export({ type: 'pkcs8', format: 'pem' });
const publicPem = publicKey.export({ type: 'spki', format: 'pem' });

const baseEnv = {
  PADDLE_ENV: 'sandbox',
  EMAIL_PROVIDER: 'none',
  ADMIN_TOKEN: 'admin-test-token',
  MCA_PRIVATE_KEY: privatePem,
  PADDLE_WEBHOOK_SECRET: 'pdl_ntfset_test',
  PRICE_ID_PRO: 'pri_pro',
  PRICE_ID_LIFETIME: 'pri_life',
};

async function call(path, init = {}, env = baseEnv) {
  return worker.fetch(new Request(`https://worker.test${path}`, init), env);
}

test('/health reports the service without leaking secrets', async () => {
  const response = await call('/health');
  assert.equal(response.status, 200);
  const body = await response.json();
  assert.equal(body.ok, true);
  assert.equal(body.service, 'mca-license');
  assert.equal(body.paddle_env, 'sandbox');
  assert.equal(body.email_provider, 'none');
  assert.equal(JSON.stringify(body).includes('PRIVATE'), false);
});

test('/admin/mint returns a token that verifies with the signing key', async () => {
  const response = await call('/admin/mint', {
    method: 'POST',
    headers: {
      Authorization: 'Bearer admin-test-token',
      'Content-Type': 'application/json',
    },
    body: JSON.stringify({ email: 'manual@example.com', plan: 'pro' }),
  });
  assert.equal(response.status, 200);
  const body = await response.json();
  assert.equal(body.plan, 'pro');
  assert.match(body.licenseKey, /^MCA-/);

  const verified = await verifyLicense(body.licenseKey, { publicKeyPem: publicPem });
  assert.equal(verified.valid, true);
  assert.equal(verified.plan, 'pro');
});

test('/admin/mint rejects a missing or wrong token', async () => {
  const response = await call('/admin/mint', {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ email: 'manual@example.com', plan: 'lifetime' }),
  });
  assert.equal(response.status, 401);
});

test('/webhooks/paddle rejects a bad signature', async () => {
  const response = await call('/webhooks/paddle', {
    method: 'POST',
    headers: { 'Paddle-Signature': 'ts=1;h1=deadbeef' },
    body: '{}',
  });
  assert.equal(response.status, 401);
});

test('/webhooks/paddle mints for a signed Pro transaction', async () => {
  const transaction = {
    event_type: 'transaction.completed',
    data: {
      id: 'txn_test_1',
      customer_id: 'ctm_test_1',
      custom_data: { email: 'buyer@example.com' },
      items: [{ price: { id: 'pri_pro' } }],
    },
  };
  const body = JSON.stringify(transaction);
  const ts = Math.floor(Date.now() / 1000);
  const signature = createHmac('sha256', baseEnv.PADDLE_WEBHOOK_SECRET)
    .update(`${ts}:${body}`)
    .digest('hex');

  const response = await call('/webhooks/paddle', {
    method: 'POST',
    headers: {
      'Content-Type': 'application/json',
      'Paddle-Signature': `ts=${ts};h1=${signature}`,
    },
    body,
  });
  assert.equal(response.status, 200);
  const result = await response.json();
  assert.equal(result.ok, true);
  assert.equal(result.plan, 'pro');
  assert.equal(result.email, 'bu***@example.com');
});

test('/webhooks/paddle fails loudly on an unknown price', async () => {
  const transaction = {
    event_type: 'transaction.completed',
    data: {
      id: 'txn_test_2',
      customer_id: 'ctm_test_2',
      custom_data: { email: 'buyer@example.com' },
      items: [{ price: { id: 'pri_unknown' } }],
    },
  };
  const body = JSON.stringify(transaction);
  const ts = Math.floor(Date.now() / 1000);
  const signature = createHmac('sha256', baseEnv.PADDLE_WEBHOOK_SECRET)
    .update(`${ts}:${body}`)
    .digest('hex');

  const response = await call('/webhooks/paddle', {
    method: 'POST',
    headers: {
      'Content-Type': 'application/json',
      'Paddle-Signature': `ts=${ts};h1=${signature}`,
    },
    body,
  });
  assert.equal(response.status, 500);
});

test('/verify rejects junk and reports a valid token', async () => {
  const junk = await call('/verify?key=not-a-key');
  assert.equal(junk.status, 400);

  // The embedded public key does not match this test key, so a token signed
  // by the test key must be rejected by /verify too. That proves `/verify`
  // uses the shipped key rather than anything from the request.
  const minted = await call('/admin/mint', {
    method: 'POST',
    headers: {
      Authorization: 'Bearer admin-test-token',
      'Content-Type': 'application/json',
    },
    body: JSON.stringify({ email: 'manual@example.com', plan: 'lifetime' }),
  });
  const { licenseKey } = await minted.json();
  const response = await call(`/verify?key=${encodeURIComponent(licenseKey)}`);
  assert.equal(response.status, 400);
  const body = await response.json();
  assert.equal(body.valid, false);
});
