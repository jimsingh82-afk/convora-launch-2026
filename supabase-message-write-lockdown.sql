-- CONVORA: prevent browser clients from forging or altering inbox messages.
-- Apply AFTER supabase-schema.sql and before enabling any client-side reply feature.
-- The WhatsApp webhook uses the server-side service_role key, which bypasses RLS.
-- Do not expose the service_role key to the browser.

begin;

-- Remove the broad team policy that previously allowed authenticated team members
-- to insert, update, and delete message rows directly.
drop policy if exists "messages team manage" on public.messages;

-- Team members may read messages only within workspaces where they have a role.
drop policy if exists "messages team read" on public.messages;
create policy "messages team read"
on public.messages
for select
to authenticated
using (
  public.has_workspace_role(
    workspace_id,
    array['owner','admin','manager','agent']
  )
);

-- RLS policies alone are not a substitute for SQL privileges. Explicitly remove
-- direct write privileges from browser-facing roles, including any PUBLIC grant.
revoke all on table public.messages from public, anon, authenticated;
grant select on table public.messages to authenticated;

-- The webhook's service-role client must retain the permissions needed for
-- message upserts and inbox reads after browser-facing grants are revoked.
grant select, insert, update on table public.messages to service_role;

commit;

comment on policy "messages team read" on public.messages is
'Workspace members can read inbox messages; browser clients cannot create, edit, or delete message records.';
