# CONVORA India launch checklist

## Preview and hosting
- [ ] Extract ZIP and preview `index.html`.
- [ ] Deploy full folder to HTTPS hosting.
- [ ] Test PWA install on Android Chrome and iPhone Safari.

## Supabase
- [ ] Run SQL in the exact order in README-INDIA.md.
- [ ] Configure email verification and redirect URLs.
- [ ] Review `convora-invite-workspace-member` Edge Function: verify JWT is enabled, service-role key is server-only, caller role is checked server-side, and origin/redirect allowlists are exact.
- [ ] Configure Supabase Auth email delivery and `CONVORA_INVITE_REDIRECT_URL`; test invitation delivery to controlled addresses only in staging. Confirm default Supabase email limits before relying on it.
- [ ] Test owner/admin invitations for agent and manager roles, manager invitations for agents only, agent denial, invalid email, duplicate/existing account handling, cross-workspace denial, and membership/audit persistence. Existing-account joining is not supported by this initial endpoint.
- [ ] Confirm a failed membership insert after an email send is manually reconciled before any resend; the endpoint reports this partial outcome explicitly.
- [ ] Test workspace isolation using two different user accounts.
- [ ] Verify RLS policies for every table and role.
- [ ] Run `supabase-membership-hardening.sql` after the other migrations; test owner/admin role boundaries and confirm only the owner can grant admin access.
- [ ] Run `supabase-tenant-integrity.sql`; resolve any preflight errors and test cross-workspace contact/conversation/message references.
- [ ] Run `supabase-inbox-assignment.sql`; verify only owners/admins/managers can assign agents, agents can change status only on unassigned or self-assigned conversations, and each change creates an audit log.
- [ ] Run `supabase-inbox-hardening.sql`; resolve duplicate active threads and verify provider message IDs are unique.
- [ ] Run `supabase-whatsapp-delivery-status.sql`; verify sent/delivered/read/failed receipts update the correct outbound message without regressing newer statuses.
- [ ] Run `supabase-whatsapp-outbound-queue.sql`; verify only opted-in contacts with `opted_in_at`, no `opted_out_at`, an approved template and a connected WhatsApp phone can be queued.
- [ ] Verify duplicate idempotency keys return the original job only for the identical payload; changed payloads must be rejected.
- [ ] Confirm authenticated users cannot mark templates approved and no queue worker or Meta send endpoint is enabled.
- [ ] Verify service-role-only queue claim/finish RPCs, claim-token ownership, five-minute lease recovery and five-attempt exhaustion behavior using a non-production Supabase project.
- [ ] Before enabling a sender, re-check opt-in immediately before the Meta request, verify template approval from Meta, validate phone-number mapping, enforce per-workspace rate limits and prevent duplicate provider submissions.
- [ ] Keep `WHATSAPP_SENDING_ENABLED` unset/false; configure the outbound worker only in a non-production project first.
- [ ] Set `CONVORA_OUTBOUND_WORKER_SECRET`, `WHATSAPP_ACCESS_TOKEN`, `META_GRAPH_API_VERSION`, `SUPABASE_URL` and `SUPABASE_SERVICE_ROLE_KEY` as Edge Function secrets only; never expose them in browser code or Git.
- [ ] Test disabled mode returns without claiming jobs; test valid/invalid worker authentication, Meta 429 handling, permanent errors, ambiguous timeouts, message persistence and webhook delivery receipts.
- [ ] Verify `whatsapp_outbound_rate_limits` defaults to one reservation per workspace per rolling minute; test concurrent workers and confirm rate-limited jobs do not consume attempts.
- [ ] Verify `convora_mark_whatsapp_submitting` persists before the Meta request; simulate a crash after the marker and confirm the expired job becomes `needs_reconciliation` and is never auto-retried.
- [ ] Reconcile uncertain submissions against Meta before any manual retry; this is duplicate-risk reduction, not an exactly-once guarantee.
- [ ] Test backup and restore.

## Indian payments and compliance
- [ ] Create Razorpay or Cashfree merchant account and complete KYC.
- [ ] Implement server-side order creation and signature-verified webhooks.
- [ ] Enforce plan limits server-side; do not trust browser state.
- [ ] Configure GST invoices, refund/cancellation policy and applicable tax review.
- [ ] Publish privacy policy, terms and support contact.

## WhatsApp and AI
- [ ] Complete Meta business/app setup and WhatsApp Cloud API onboarding.
- [ ] Run `supabase-whatsapp-webhook-retry.sql` after `supabase-upgrade-05.sql`; test first delivery, duplicate delivery, failed-event retry, concurrent claim exclusion and five-minute stale-lease recovery in staging.
- [ ] Verify webhook finalization/failure updates are fenced by the processing claim token; never deploy webhook source without this migration.
- [ ] Confirm `supabase/functions/convora-whatsapp--webhook-/` targets the existing deployed function `convora-whatsapp--webhook-`; deploy only after reviewed migrations, secrets and staging tests.
- [ ] Configure the WhatsApp phone-number ID to exactly one connected workspace in `provider_connection_metadata`.
- [ ] Deploy the verified webhook and message-processing functions only after staging tests.
- [ ] Send a real inbound STOP test from an opted-in test contact and verify cloud opt-out, event status and logs.
- [ ] Send a normal inbound message and verify it is stored and appears in the cloud conversation list.\n- [ ] Verify Team Inbox conversation selection and transcript loading (up to 200 messages, timestamps and delivery states) against staging data; test role-checked agent assignment and audited status changes. Outbound replies and realtime updates remain disabled.
- [ ] Implement approved-template sending, opt-in evidence and opt-out handling.
- [ ] Add AI provider server-side with rate limits, usage caps and human handoff.
- [ ] Test delivery, retries, idempotency and audit trails.

## Native apps
- [ ] Generate Android/iOS projects using Capacitor.
- [ ] Test push notifications, deep links, keyboard, safe areas and auth redirects.
- [ ] Configure Android signing and Google Play listing.
- [ ] Build/sign iOS on a Mac with Xcode and configure App Store listing.
