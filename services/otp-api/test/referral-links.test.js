import assert from 'node:assert/strict';
import test from 'node:test';

import { playStoreReferralLink } from '../src/referrals/links.js';

test('Play link contains the package and encoded install referrer', () => {
  const link = new URL(playStoreReferralLink('com.example.app', 'cr123456abcdef'));
  assert.equal(link.origin, 'https://play.google.com');
  assert.equal(link.searchParams.get('id'), 'com.example.app');
  const referrer = new URLSearchParams(link.searchParams.get('referrer'));
  assert.equal(referrer.get('referral_code'), 'CR123456ABCDEF');
});

test('requires a real package ID and well-formed code', () => {
  assert.throws(() => playStoreReferralLink('', 'CR123456ABCDEF'));
  assert.throws(() => playStoreReferralLink('com.example.app', 'invalid'));
});
