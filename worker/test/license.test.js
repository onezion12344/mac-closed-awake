import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { generateKeyPairSync } from 'node:crypto';

import {
  PUBLIC_KEY_DER,
  buildPayload,
  mintLicense,
  signPayload,
  verifyLicense,
} from '../src/license.js';

function testKeyPair() {
  const { publicKey, privateKey } = generateKeyPairSync('ed25519');
  return {
    privatePem: privateKey.export({ type: 'pkcs8', format: 'pem' }),
    publicPem: publicKey.export({ type: 'spki', format: 'pem' }),
  };
}

test('sign/verify round-trip keeps email, plan and updates window', async () => {
  const { privatePem, publicPem } = testKeyPair();
  const issuedAt = 1_800_000_000_000;

  const { licenseKey, payload } = await mintLicense(privatePem, {
    email: 'buyer@example.com',
    plan: 'pro',
    issuedAt,
  });

  assert.match(licenseKey, /^MCA-[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+$/);
  assert.equal(payload.plan, 'pro');
  assert.equal(payload.updates_until, issuedAt + 365 * 24 * 60 * 60 * 1000);
  // 1.x compatibility fields.
  assert.equal(payload.tier, 'pro');
  assert.equal(payload.ts, issuedAt);

  const result = await verifyLicense(licenseKey, { publicKeyPem: publicPem, now: issuedAt });
  assert.equal(result.valid, true);
  assert.equal(result.email, 'buyer@example.com');
  assert.equal(result.plan, 'pro');
  assert.equal(result.issuedAt, issuedAt);
  assert.equal(result.updatesUntil, payload.updates_until);
  assert.equal(result.updatesValid, true);
});

test('lifetime tokens have no updates window and never expire updates', async () => {
  const { privatePem, publicPem } = testKeyPair();
  const { licenseKey, payload } = await mintLicense(privatePem, {
    email: 'lifetime@example.com',
    plan: 'lifetime',
    issuedAt: 1_700_000_000_000,
  });

  assert.equal(payload.updates_until, null);
  const result = await verifyLicense(licenseKey, {
    publicKeyPem: publicPem,
    now: 2_000_000_000_000,
  });
  assert.equal(result.valid, true);
  assert.equal(result.plan, 'lifetime');
  assert.equal(result.updatesValid, true);
});

test('expired updates stay a valid license but flag the update window', async () => {
  const { privatePem, publicPem } = testKeyPair();
  const issuedAt = 1_700_000_000_000;
  const { licenseKey, payload } = await mintLicense(privatePem, {
    email: 'pro@example.com',
    plan: 'pro',
    issuedAt,
  });

  const afterWindow = payload.updates_until + 24 * 60 * 60 * 1000;
  const expired = await verifyLicense(licenseKey, { publicKeyPem: publicPem, now: afterWindow });
  assert.equal(expired.valid, true);
  assert.equal(expired.updatesValid, false);

  const inGrace = await verifyLicense(licenseKey, {
    publicKeyPem: publicPem,
    now: afterWindow,
    graceDays: 7,
  });
  assert.equal(inGrace.valid, true);
  assert.equal(inGrace.updatesValid, true);
});

test('a tampered payload fails signature verification', async () => {
  const { privatePem, publicPem } = testKeyPair();
  const { licenseKey } = await mintLicense(privatePem, {
    email: 'buyer@example.com',
    plan: 'lifetime',
  });

  const body = licenseKey.slice(4).split('.');
  const flipped = body[0][0] === 'A' ? 'B' : 'A';
  const tampered = `MCA-${flipped}${body[0].slice(1)}.${body[1]}`;

  const result = await verifyLicense(tampered, { publicKeyPem: publicPem });
  assert.equal(result.valid, false);
  assert.equal(result.reason, 'Invalid signature');
});

test('a legacy 1.x payload still verifies and maps tier to plan', async () => {
  const { privatePem, publicPem } = testKeyPair();
  const legacy = await signPayload(privatePem, {
    email: 'old@example.com',
    tier: 'lifetime',
    ts: 1_700_000_000_000,
  });

  const result = await verifyLicense(legacy, { publicKeyPem: publicPem });
  assert.equal(result.valid, true);
  assert.equal(result.plan, 'lifetime');
  assert.equal(result.issuedAt, 1_700_000_000_000);
  assert.equal(result.updatesUntil, null);
  assert.equal(result.updatesValid, true);
});

test('legacy monthly and updates tiers remain verifiable', async () => {
  const { privatePem, publicPem } = testKeyPair();
  for (const tier of ['monthly', 'updates']) {
    const token = await signPayload(privatePem, {
      email: 'legacy@example.com',
      tier,
      ts: 1_700_000_000_000,
    });
    const result = await verifyLicense(token, { publicKeyPem: publicPem });
    assert.equal(result.valid, true);
    assert.equal(result.plan, tier);
    assert.equal(result.updatesValid, true);
  }
});

test('malformed envelopes and missing fields are rejected', async () => {
  const { privatePem, publicPem } = testKeyPair();
  const noEmail = await signPayload(privatePem, { plan: 'pro', issued_at: 1 });

  for (const code of [null, '', 'not-a-code', 'MCA-no-dot', 'MCA-.signature', 'MCA-payload.']) {
    assert.equal((await verifyLicense(code, { publicKeyPem: publicPem })).valid, false);
  }
  assert.equal((await verifyLicense(noEmail, { publicKeyPem: publicPem })).valid, false);
});

test('buildPayload rejects unknown plans and invalid emails', () => {
  assert.throws(() => buildPayload({ email: 'no-at-sign', plan: 'pro' }), /valid email/);
  assert.throws(() => buildPayload({ email: 'buyer@example.com', plan: 'team' }), /Unknown plan/);
});

test('worker public key matches the key the app embeds', () => {
  const rootLicense = readFileSync(new URL('../../license.js', import.meta.url), 'utf8');
  const match = rootLicense.match(
    /-----BEGIN PUBLIC KEY-----([\s\S]*?)-----END PUBLIC KEY-----/
  );
  assert.ok(match, 'license.js must contain an Ed25519 public key');
  assert.equal(match[1].replace(/\s+/g, ''), PUBLIC_KEY_DER);
});
