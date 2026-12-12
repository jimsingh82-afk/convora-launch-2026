# CONVORA — Upgrade 05

This package builds on the supplied Upgrade 04 app snapshot. It preserves the existing dashboard and adds a secure-integration foundation for WhatsApp webhooks, team access, conversations/AI, and subscription lifecycle work.

## Included
- `index.html` — existing CONVORA dashboard with an Upgrade 05 readiness panel.
- `supabase-upgrade-05.sql` — additive database migration for non-secret provider metadata, a private webhook inbox, invitation records, and operational indexes.
- `supabase/functions/convora-whatsapp-webhook/index.ts` — Supabase Edge Function scaffold for Meta webhook verification and HMAC signature validation.
- Existing Supabase schema/auth SQL and launch checklist from the supplied project.

## Apply the database migration
1. Open Supabase → SQL Editor.
2. Confirm `supabase-schema.sql` and `supabase-auth-workspace.sql` were run successfully. If you separately applied the Upgrade 04 index migration, it can remain in place.
3. Run `supabase-upgrade-05.sql`.
4. Review RLS and permissions in a test project before using real customer data.

## Deploy the WhatsApp webhook receiver
From a project folder configured with the Supabase CLI:

```bash
supabase functions deploy convora-whatsapp-webhook
supabase secrets set WHATSAPP_VERIFY_TOKEN=your-long-random-verification-token
supabase secrets set META_APP_SECRET=your-meta-app-secret
supabase secrets set SUPABASE_URL=https://YOUR_PROJECT.supabase.co
supabase secrets set SUPABASE_SERVICE_ROLE_KEY=your-service-role-key
```

Set the Meta webhook callback URL to:

`https://YOUR_PROJECT.supabase.co/functions/v1/convora-whatsapp-webhook`

Subscribe to the WhatsApp `messages` webhook field in Meta. Keep the verification token and app secret private. The service-role key must exist only in Edge Function secrets.

## Important current limits
- The webhook receiver validates and stores verified webhook events. It does **not** yet convert events into conversation/message rows, send replies, or process delivery statuses.
- No WhatsApp messages are sent by this build.
- No AI model is called and chatbot auto-replies remain disabled.
- Team invitation rows are a private backend foundation; invite-email delivery and acceptance endpoints are not implemented.
- Subscription records are not a payment integration. No checkout, payment capture, refunds, or automated plan enforcement are active.
- Provider secrets are never entered into the dashboard. Use Supabase Edge Function secrets.

## Production checklist before real customer use
- Verify Meta app mode, business verification, phone number, templates, webhook subscriptions, and policy compliance.
- Add a separate webhook processor with idempotency, event retries, retention, and error monitoring.
- Implement server-side message sending with opt-in checks, template-window rules, rate limits, and audit logs.
- Implement AI with explicit human handoff, workspace isolation, privacy controls, and per-workspace usage limits.
- Implement invitation authorization and payment-provider signature verification server-side.
- Review every RLS policy with owner/admin/manager/agent/member test accounts.
