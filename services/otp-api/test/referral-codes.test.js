import assert from 'node:assert/strict';
import test from 'node:test';

import { ensureReferralCode } from '../src/referrals/codes.js';

function fakeFirestore() {
  const documents = new Map();
  return {
    documents,
    collection: (collection) => ({ doc: (id) => `${collection}/${id}` }),
    async runTransaction(callback) {
      const writes = [];
      const result = await callback({
        get: async (ref) => ({
          exists: documents.has(ref),
          data: () => documents.get(ref),
        }),
        create: (ref, value) => writes.push([ref, value]),
      });
      for (const [ref, value] of writes) {
        assert.equal(documents.has(ref), false);
        documents.set(ref, value);
      }
      return result;
    },
  };
}

test('reuses a user’s code and reserves the reverse lookup', async () => {
  const db = fakeFirestore();
  const first = await ensureReferralCode(db, 'rider-1', {
    newCode: () => 'CR111111111111',
  });
  const second = await ensureReferralCode(db, 'rider-1', {
    newCode: () => 'CR222222222222',
  });
  assert.equal(first, 'CR111111111111');
  assert.equal(second, first);
  assert.equal(db.documents.get(`app_referral_codes/${first}`).userId, 'rider-1');
  assert.equal(db.documents.has('app_referral_codes/CR222222222222'), false);
});

test('retries a collision without changing its original owner', async () => {
  const db = fakeFirestore();
  await ensureReferralCode(db, 'driver-1', { newCode: () => 'CR111111111111' });
  const candidates = ['CR111111111111', 'CR222222222222'];
  const code = await ensureReferralCode(db, 'rider-1', {
    newCode: () => candidates.shift(),
  });
  assert.equal(code, 'CR222222222222');
  assert.equal(db.documents.get('app_referral_codes/CR111111111111').userId, 'driver-1');
});

test('rejects invalid users and exhausts collisions without overwriting', async () => {
  const db = fakeFirestore();
  await assert.rejects(ensureReferralCode(db, 'invalid/user'));
  await ensureReferralCode(db, 'driver-1', { newCode: () => 'CR111111111111' });
  await assert.rejects(
    ensureReferralCode(db, 'rider-1', { newCode: () => 'CR111111111111' }),
    /Unable to reserve/,
  );
  assert.equal(db.documents.get('app_referral_codes/CR111111111111').userId, 'driver-1');
  assert.equal(db.documents.has('app_referral_accounts/rider-1'), false);
});
