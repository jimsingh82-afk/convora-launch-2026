# CONVORA India Edition — Upgrade 06

This is the India-first development release of CONVORA, built from the reviewed Upgrade 05 project.

## India launch settings
- Country: India (IN)
- Currency: INR (₹)
- Locale: en-IN
- Default timezone: Asia/Kolkata
- Pricing: Starter ₹499/month; Growth ₹999/month; Pro ₹1,999/month; Enterprise custom
- Indian payment gateway choices: Razorpay or Cashfree (credentials and server-side checkout still need configuration)
- Native app identifier: `com.convora.india`

Annual prices in the dashboard are 10 monthly payments (two months discounted): ₹4,990, ₹9,990 and ₹19,990.

## Included
- Existing CONVORA dashboard and modules from reviewed Upgrade 05.
- Existing Supabase authentication/workspace starter and WhatsApp webhook verification scaffold.
- India-only INR plan catalogue migration.
- PWA manifest, install icons and service worker.
- Your supplied Capacitor configuration for Android/iOS wrappers.
- Indian setup checklist and deployment instructions.

## Quick web preview
1. Extract this ZIP.
2. Open `index.html` for a UI preview. Browser-local data is only a demo and does not sync between devices; Supabase authentication and cloud features require a deployed HTTPS origin.
3. For installation and service-worker support, deploy the folder to HTTPS hosting (for example Netlify). Android Chrome can offer Install; iPhone users open the deployed site in Safari → Share → Add to Home Screen.

## Supabase setup order
1. Create or use your Supabase project.
2. Run `supabase-schema.sql`.
3. Run `supabase-security-hardening.sql`.
4. Run `supabase-auth-workspace.sql`.
5. Run `supabase-upgrade-05.sql`.
6. Run `supabase-india-upgrade.sql`.
7. Run `supabase-membership-hardening.sql` to prevent admins from granting privileged roles or changing the workspace owner. Test on a non-production project first.
8. Run `supabase-tenant-integrity.sql` to prevent cross-workspace conversation/contact/message references. It performs a preflight check and stops if existing rows need repair; test on a non-production project first.
9. Run `supabase-inbox-assignment.sql` to enable audited conversation assignment/status RPCs, restrict assignment to owners/admins/managers, and let agents update only unassigned or self-assigned conversations. Test role boundaries on a non-production project first.
10. Run `supabase-inbox-hardening.sql` to enforce one active thread per contact/channel and provider-message idempotency. Resolve any preflight errors and test on a non-production project first.
11. Run `supabase-whatsapp-delivery-status.sql` to add delivery receipt tracking fields.
12. Run `supabase-whatsapp-outbound-queue.sql` to create the consent-checked, approved-template queue. This only queues jobs; it does not send WhatsApp messages. Template approval must be synchronized by trusted server-side code.
13. Run `supabase-whatsapp-webhook-retry.sql` after `supabase-upgrade-05.sql` and before deploying the WhatsApp webhook. It adds an atomic five-minute event claim lease and retry recovery for failed/crashed webhook processing. Test duplicate delivery, failed-event retry, concurrent claims and expired-lease recovery on a non-production project.
13. Configure Supabase Auth redirect URLs for the deployed HTTPS domain.
14. For team invitations, configure `CONVORA_INVITE_REDIRECT_URL` to the reviewed invitation landing URL and optionally `CONVORA_APP_ORIGIN` to the exact HTTPS app origin. Set `SUPABASE_ANON_KEY` alongside `SUPABASE_URL` and `SUPABASE_SERVICE_ROLE_KEY` as Edge Function secrets; the service-role key must remain server-side.
15. Review and deploy `supabase/functions/convora-invite-workspace-member/index.ts` only after staging tests. Supabase Auth email delivery must be configured; the default email service may restrict recipients and is not a production email service. Existing-account invitations are intentionally unsupported in this first version.
16. Enter only the Supabase Project URL and anon/publishable key in the app. Never use the service-role key in the browser.


The WhatsApp webhook source under `supabase/functions/convora-whatsapp--webhook-/` is a scaffold only. It uses the service-role-only `convora_claim_provider_webhook_event` RPC from `supabase-whatsapp-webhook-retry.sql`; failed events can be reclaimed and stale processing leases expire after five minutes. This is not deployed until the migration and staging tests are complete. Its folder name now matches the existing Supabase function name `convora-whatsapp--webhook-`. This is source alignment only; do not deploy until the reviewed migrations, secrets and staging tests are complete.

## Android and iPhone native builds
Requires Node.js 20+ and npm. Run:
```bash
npm install
npx cap add android
npx cap add ios
npx cap sync
```
Open the Android project in Android Studio to build/sign the Android app. iOS requires a Mac with Xcode and Apple signing configuration. This ZIP contains native wrapper configuration, not a ready APK/AAB/IPA.

## Important — not yet a live commercial SaaS
The dashboard still contains local/demo operations. The WhatsApp webhook scaffold verifies inbound events, stores inbound messages for the Team Inbox conversation list and updates outbound delivery receipts, including receipt-only webhook events; it does not send messages. The Team Inbox lists recent cloud conversations, supports status changes, loads a selected conversation's latest 200 messages on demand with timestamps and outbound delivery status, and provides role-checked agent assignment through audited database RPCs. Owners/admins/managers can assign workspace agents; agents can change status only on unassigned or self-assigned conversations. Message text is inserted as text (not interpreted as HTML). Outbound replies and realtime updates are not enabled; reply sending remains disabled. The protected outbound queue only accepts opted-in contacts and approved templates. It now includes service-role-only claim/finish RPCs with five-attempt limits, five-minute leases and claim-token checks. The separate `supabase/functions/convora-whatsapp-outbound-worker/` Edge Function is a disabled-by-default sender scaffold. It requires a private worker secret, `WHATSAPP_SENDING_ENABLED=true`, server-held Meta credentials and an explicit Graph API version. It sends approved templates only, re-checks consent and connection immediately before calling Meta, and stops ambiguous provider outcomes for manual reconciliation. It processes at most one job per invocation and the queue reserves a persistent default maximum of one send per workspace per 60-second window (service-role-controlled `whatsapp_outbound_rate_limits.max_per_minute`). Before calling Meta, the worker durably changes the job to `submitting`; an expired `submitting` lease becomes `needs_reconciliation` and is never automatically retried. Timeouts, malformed provider responses and post-acceptance persistence failures also require manual reconciliation. This reduces duplicate-send risk but is not an exactly-once guarantee: verify Meta status before any manual retry. Do not enable production sending until rate-limit concurrency, Meta template synchronization, crash recovery and end-to-end tests are complete. AI responses, campaign sending, Meta ad publishing, Razorpay/Cashfree checkout, refunds, subscription enforcement, usage enforcement, production monitoring are not fully implemented. A source-only workspace invitation Edge Function and UI scaffold now exist; invitations remain inactive until the function is deployed, Auth email delivery and redirect URLs are configured, and staging tests pass. The SQL catalogue defines prices and limits but does not enforce them. Provider approval, credentials, secure Edge Functions, verified webhooks and end-to-end tests are required before charging customers or sending real campaigns.

WhatsApp message charges, GST and payment-gateway fees are separate from CONVORA subscription pricing. Confirm current Meta India rates and tax treatment before publishing customer invoices. Obtain valid opt-in, honor opt-outs and use approved templates where required.

## Security
Never place WhatsApp access tokens, Meta app secrets, Razorpay/Cashfree secret keys, AI API keys or Supabase service-role keys in browser JavaScript, localStorage or this ZIP. Store secrets only as server-side environment variables / Supabase Edge Function secrets.
