import crypto from 'node:crypto';
import { promisify } from 'node:util';
import express from 'express';

const scrypt = promisify(crypto.scrypt);
const WINDOW_MS = 15 * 60 * 1000;
const MAX_ATTEMPTS = 20;

/** Dedicated, opt-in review credentials. Disabled unless fully configured. */
export function createReviewRouter({ getConfig, getDb, issueToken, now = Date.now }) {
  const router = express.Router();
  router.post('/login', async (req, res) => {
    const role = req.body?.role;
    const email = typeof req.body?.email === 'string' ? req.body.email.trim().toLowerCase() : '';
    const password = typeof req.body?.password === 'string' ? req.body.password : '';
    if (!['rider', 'driver'].includes(role) || !email || Buffer.byteLength(password) > 128) {
      return res.status(400).json({ error: 'invalid_request', message: 'Unable to sign in.' });
    }

    const config = getConfig(role);
    if (!config || email !== config.email || !/^[a-f0-9]{32}$/i.test(config.salt) || !/^[a-f0-9]{128}$/i.test(config.hash)) {
      return res.status(401).json({ error: 'invalid_credentials', message: 'Unable to sign in.' });
    }

    try {
      // Count attempts transactionally in Firestore so restarts and replicas do
      // not reset the limit. Fail closed when the limiter is unavailable.
      const db = getDb();
      const key = crypto.createHash('sha256').update(`${role}:${email}:${req.ip}`).digest('hex');
      const ref = db.collection('play_review_signin_attempts').doc(key);
      const currentTime = now();
      const allowed = await db.runTransaction(async (tx) => {
        const snap = await tx.get(ref);
        const data = snap.exists ? snap.data() : null;
        const fresh = !data || currentTime - data.windowStart >= WINDOW_MS || currentTime < data.windowStart;
        const count = fresh ? 0 : data.count;
        if (!Number.isInteger(count) || count >= MAX_ATTEMPTS) return false;
        tx.set(ref, { windowStart: fresh ? currentTime : data.windowStart, count: count + 1 });
        return true;
      });
      if (!allowed) return res.status(429).json({ error: 'too_many_attempts', message: 'Please try again later.' });

      const actual = await scrypt(password, Buffer.from(config.salt, 'hex'), 64);
      const expected = Buffer.from(config.hash, 'hex');
      if (!crypto.timingSafeEqual(actual, expected)) {
        return res.status(401).json({ error: 'invalid_credentials', message: 'Unable to sign in.' });
      }
      const result = await issueToken(role, email);
      if (!result?.token || !result.uid) throw new Error('Review account unavailable');
      res.set('Cache-Control', 'no-store');
      return res.json({ ok: true, email, role, uid: result.uid, firebaseCustomToken: result.token });
    } catch (error) {
      console.error('Review sign-in unavailable:', error?.code || 'service_error');
      return res.status(503).json({ error: 'service_unavailable', message: 'Sign-in is temporarily unavailable.' });
    }
  });
  return router;
}

export function reviewConfigFromEnvironment(role) {
  const prefix = role === 'rider' ? 'PLAY_REVIEW_RIDER' : 'PLAY_REVIEW_DRIVER';
  return {
    email: (process.env[`${prefix}_EMAIL`] || '').trim().toLowerCase(),
    salt: (process.env[`${prefix}_SALT`] || '').trim(),
    hash: (process.env[`${prefix}_HASH`] || '').trim(),
  };
}
