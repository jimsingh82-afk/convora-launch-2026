# CONVORA India launch checklist

## Preview and hosting
- [ ] Extract ZIP and preview `index.html`.
- [ ] Deploy full folder to HTTPS hosting.
- [ ] Test PWA install on Android Chrome and iPhone Safari.

## Supabase
- [ ] Run SQL in the exact order in README-INDIA.md.
- [ ] Configure email verification and redirect URLs.
- [ ] Test workspace isolation using two different user accounts.
- [ ] Verify RLS policies for every table and role.
- [ ] Run `supabase-membership-hardening.sql` after the other migrations; test owner/admin role boundaries and confirm only the owner can grant admin access.
- [ ] Test backup and restore.

## Indian payments and compliance
- [ ] Create Razorpay or Cashfree merchant account and complete KYC.
- [ ] Implement server-side order creation and signature-verified webhooks.
- [ ] Enforce plan limits server-side; do not trust browser state.
- [ ] Configure GST invoices, refund/cancellation policy and applicable tax review.
- [ ] Publish privacy policy, terms and support contact.

## WhatsApp and AI
- [ ] Complete Meta business/app setup and WhatsApp Cloud API onboarding.
- [ ] Deploy verified webhook and message-processing functions.
- [ ] Implement approved-template sending, opt-in evidence and opt-out handling.
- [ ] Add AI provider server-side with rate limits, usage caps and human handoff.
- [ ] Test delivery, retries, idempotency and audit trails.

## Native apps
- [ ] Generate Android/iOS projects using Capacitor.
- [ ] Test push notifications, deep links, keyboard, safe areas and auth redirects.
- [ ] Configure Android signing and Google Play listing.
- [ ] Build/sign iOS on a Mac with Xcode and configure App Store listing.
