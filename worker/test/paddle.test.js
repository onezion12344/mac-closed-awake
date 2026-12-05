import test from 'node:test';
import assert from 'node:assert/strict';
import { createHmac } from 'node:crypto';

import {
  fetchPaddleCustomerEmail,
  planForPriceId,
  planForTransaction,
  verifyPaddleSignature,
} from '../src/paddle.js';

const SECRET = 'pdl_ntfset_test_secret';

function sign(body, ts, secret = SECRET) {
  return createHmac('sha256', secret).update(`${ts}:${body}`).digest('hex');
}

test('accepts a correctly signed Paddle webhook', async () => {
  const body = JSON.stringify({ event_type: 'transaction.completed' });
  const ts = Math.floor(Date.now() / 1000);
  const header = `ts=${ts};h1=${sign(body, ts)}`;

  const result = await verifyPaddleSignature(body, header, SECRET);
  assert.equal(result.valid, true);
  assert.equal(result.timestamp, ts);
});

test('rejects a modified body and a wrong secret', async () => {
  const body = JSON.stringify({ event_type: 'transaction.completed' });
  const ts = Math.floor(Date.now() / 1000);
  const header = `ts=${ts};h1=${sign(body, ts)}`;

  assert.equal((await verifyPaddleSignature(body + ' ', header, SECRET)).valid, false);
  assert.equal((await verifyPaddleSignature(body, header, 'wrong')).valid, false);
});

test('rejects a stale timestamp and a malformed header', async () => {
  const body = '{}';
  const staleTs = Math.floor(Date.now() / 1000) - 60;
  const stale = `ts=${staleTs};h1=${sign(body, staleTs)}`;
  assert.equal((await verifyPaddleSignature(body, stale, SECRET)).valid, false);

  assert.equal((await verifyPaddleSignature(body, 'nonsense', SECRET)).valid, false);
  assert.equal((await verifyPaddleSignature(body, null, SECRET)).valid, false);
  assert.equal((await verifyPaddleSignature(body, 'ts=1;h1=abc', '')).valid, false);
});

test('maps price IDs to plans from Worker vars only', () => {
  const env = { PRICE_ID_PRO: 'pri_pro', PRICE_ID_LIFETIME: 'pri_life' };

  assert.equal(planForPriceId('pri_pro', env), 'pro');
  assert.equal(planForPriceId('pri_life', env), 'lifetime');
  assert.equal(planForPriceId('pri_unknown', env), null);

  assert.equal(
    planForTransaction({ items: [{ price: { id: 'pri_pro' } }] }, env),
    'pro'
  );
  assert.equal(
    planForTransaction({ items: [{ price_id: 'pri_life' }] }, env),
    'lifetime'
  );
  // A mixed/duplicated cart that contains Lifetime is Lifetime.
  assert.equal(
    planForTransaction(
      { items: [{ price: { id: 'pri_pro' } }, { price: { id: 'pri_life' } }] },
      env
    ),
    'lifetime'
  );
  assert.equal(planForTransaction({ items: [] }, env), null);
});

test('uses custom_data.email when present', async () => {
  const email = await fetchPaddleCustomerEmail(
    { PADDLE_ENV: 'sandbox' },
    null,
    { email: 'custom@example.com' }
  );
  assert.equal(email, 'custom@example.com');
});
