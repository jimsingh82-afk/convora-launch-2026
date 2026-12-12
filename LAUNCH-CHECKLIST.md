# CONVORA launch checklist — Upgrade 03

- [ ] Create a dedicated Supabase project.
- [ ] Run `supabase-schema.sql` in SQL Editor.
- [ ] Run `supabase-auth-workspace.sql` after the base schema.
- [ ] Configure Supabase Auth email verification and redirect URLs for the deployed domain.
- [ ] Add Project URL and anon/publishable key in CONVORA Settings & API.
- [ ] Create a test account and verify its email.
- [ ] Sign in and create a workspace; verify owner membership, pending Starter subscription, usage row and audit event in Supabase.
- [ ] Test with a second account and confirm it cannot access the first account's workspace.
- [ ] Implement password reset, team invitations and account deletion before public launch.
- [ ] Connect frontend data modules to authenticated workspace-scoped database queries.
- [ ] Implement and test WhatsApp, AI, Meta Ads and payment integrations server-side.
- [ ] Complete security, privacy, billing, backup and end-to-end tests before accepting paying customers.

Never store service-role keys or provider secrets in browser code.
