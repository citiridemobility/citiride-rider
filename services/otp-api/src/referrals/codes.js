import { randomBytes } from 'node:crypto';

const ACCOUNTS = 'app_referral_accounts';
const CODES = 'app_referral_codes';
const MAX_CODE_ATTEMPTS = 8;

/**
 * Reserve one code per authenticated user. Both the user-to-code and
 * code-to-user mappings are written in the same Firestore transaction.
 *
 * This module deliberately does not grant rewards or accept referral claims.
 */
export async function ensureReferralCode(db, userId, options = {}) {
  const uid = String(userId || '').trim();
  if (!uid || uid.includes('/')) throw new Error('A valid user ID is required');

  const newCode = options.newCode || (() => `CR${randomBytes(6).toString('hex').toUpperCase()}`);
  const accountRef = db.collection(ACCOUNTS).doc(uid);

  for (let attempt = 0; attempt < MAX_CODE_ATTEMPTS; attempt += 1) {
    const code = newCode();
    if (!/^CR[A-Z0-9]{12}$/.test(code)) {
      throw new Error('Invalid generated referral code');
    }
    const codeRef = db.collection(CODES).doc(code);
    const result = await db.runTransaction(async (tx) => {
      const account = await tx.get(accountRef);
      if (account.exists) {
        const existingCode = account.data()?.code;
        if (!/^CR[A-Z0-9]{12}$/.test(existingCode || '')) {
          throw new Error('Invalid existing referral account');
        }
        return existingCode;
      }

      const candidate = await tx.get(codeRef);
      if (candidate.exists) return null;

      const createdAt = new Date();
      tx.create(codeRef, { userId: uid, createdAt });
      tx.create(accountRef, { code, createdAt });
      return code;
    });
    if (result) return result;
  }

  throw new Error('Unable to reserve a unique referral code');
}
