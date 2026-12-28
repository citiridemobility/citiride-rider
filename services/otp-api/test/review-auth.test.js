import assert from 'node:assert/strict';
import crypto from 'node:crypto';
import { once } from 'node:events';
import test from 'node:test';
import express from 'express';
import { createReviewRouter } from '../src/review-auth.js';

test('review login is scoped, rate limited, and fails closed', async (t) => {
  const password = 'test-password-with-sufficient-entropy';
  const salt = 'ab'.repeat(16);
  const hash = crypto.scryptSync(password, Buffer.from(salt, 'hex'), 64).toString('hex');
  let configured = true;
  let databaseAvailable = true;
  let accountAvailable = true;
  let now = 1_000_000;
  const records = new Map();
  const db = {
    collection: () => ({ doc: (key) => key }),
    runTransaction: async (fn) => {
      if (!databaseAvailable) throw new Error('unavailable');
      return fn({
        get: async (key) => ({ exists: records.has(key), data: () => records.get(key) }),
        set: (key, value) => records.set(key, value),
      });
    },
  };
  const app = express();
  app.use(express.json());
  app.use('/v1/play-review', createReviewRouter({
    getConfig: (role) => configured && role === 'rider' ? { email: 'review@example.com', salt, hash } : null,
    getDb: () => db,
    issueToken: async () => accountAvailable ? { uid: 'rider-id', token: 'test-token' } : null,
    now: () => now,
  }));
  const server = app.listen(0, '127.0.0.1');
  await once(server, 'listening');
  t.after(() => server.close());
  const url = `http://127.0.0.1:${server.address().port}/v1/play-review/login`;
  const login = async (body) => {
    const response = await fetch(url, { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(body) });
    return { status: response.status, body: await response.json() };
  };
  const input = { role: 'rider', email: 'review@example.com', password };
  assert.equal((await login({ ...input, role: 'driver' })).status, 401);
  assert.equal((await login({ ...input, email: 'someone@example.com' })).status, 401);
  assert.equal((await login({ ...input, password: 'wrong' })).status, 401);
  const good = await login(input);
  assert.equal(good.status, 200);
  assert.equal(good.body.firebaseCustomToken, 'test-token');
  configured = false;
  assert.equal((await login(input)).status, 401);
  configured = true;
  databaseAvailable = false;
  assert.equal((await login(input)).status, 503);
  databaseAvailable = true;
  accountAvailable = false;
  assert.equal((await login(input)).status, 503);
  accountAvailable = true;
  for (let i = 0; i < 17; i++) assert.equal((await login({ ...input, password: 'wrong' })).status, 401);
  assert.equal((await login(input)).status, 429);
  now += 15 * 60 * 1000;
  assert.equal((await login(input)).status, 200);
});
