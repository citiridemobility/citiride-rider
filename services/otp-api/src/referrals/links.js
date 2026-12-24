/** Build an Android install link with a Play Install Referrer payload. */
export function playStoreReferralLink(packageId, code) {
  const id = String(packageId || '').trim();
  const referralCode = String(code || '').trim().toUpperCase();
  if (!/^[a-z][a-z0-9_]*(\.[a-z][a-z0-9_]*)+$/i.test(id)) {
    throw new Error('A valid Android application ID is required');
  }
  if (!/^CR[A-Z0-9]{12}$/.test(referralCode)) {
    throw new Error('A valid referral code is required');
  }

  const link = new URL('https://play.google.com/store/apps/details');
  link.searchParams.set('id', id);
  link.searchParams.set('referrer', new URLSearchParams({ referral_code: referralCode }).toString());
  return link.toString();
}
