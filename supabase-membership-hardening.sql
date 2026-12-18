-- CONVORA membership hardening.
-- Run after supabase-schema.sql, supabase-auth-workspace.sql and supabase-security-hardening.sql.
-- Owners alone can grant/revoke owner/admin access. Admins can manage only
-- manager/agent/member rows and cannot modify the workspace owner's membership.

drop policy if exists "workspace admins manage members" on public.workspace_members;
drop policy if exists "workspace owners manage members" on public.workspace_members;
drop policy if exists "workspace admins manage nonprivileged members" on public.workspace_members;

create policy "workspace owners manage members"
on public.workspace_members
for all to authenticated
using (public.has_workspace_role(workspace_id, array['owner']))
with check (public.has_workspace_role(workspace_id, array['owner']));

create policy "workspace admins manage nonprivileged members"
on public.workspace_members
for all to authenticated
using (
  public.has_workspace_role(workspace_id, array['admin'])
  and role in ('manager','agent','member')
  and user_id <> (select w.owner_id from public.workspaces w where w.id = workspace_id)
)
with check (
  public.has_workspace_role(workspace_id, array['admin'])
  and role in ('manager','agent','member')
  and user_id <> (select w.owner_id from public.workspaces w where w.id = workspace_id)
);

-- A connected WhatsApp phone-number ID must resolve to at most one workspace.
-- Disconnected historical connections may retain the same ID without blocking reuse.
drop index if exists public.provider_whatsapp_phone_number_uidx;
create unique index if not exists provider_connection_whatsapp_phone_connected_uidx
on public.provider_connection_metadata(provider, external_phone_number_id)
where provider = 'whatsapp_cloud'
  and connection_status = 'connected'
  and external_phone_number_id is not null;

-- Workspace ownership is not transferable through ordinary client updates.
create or replace function public.prevent_workspace_owner_change()
returns trigger
language plpgsql
set search_path = public, pg_temp
as $$
begin
  if new.owner_id is distinct from old.owner_id
     and coalesce(auth.role(), '') <> 'service_role' then
    raise exception 'Workspace ownership can only be transferred by a trusted server-side operation'
      using errcode = '42501';
  end if;
  return new;
end;
$$;

drop trigger if exists workspaces_owner_immutable on public.workspaces;
create trigger workspaces_owner_immutable
before update of owner_id on public.workspaces
for each row execute procedure public.prevent_workspace_owner_change();

revoke all on function public.prevent_workspace_owner_change() from public, anon, authenticated;

comment on function public.prevent_workspace_owner_change() is
'Prevents client-side workspace owner reassignment; trusted service-role operations may transfer ownership.';
