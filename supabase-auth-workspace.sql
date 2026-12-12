-- CONVORA Upgrade 03: secure first-workspace bootstrap for Supabase Auth.
-- Run AFTER supabase-schema.sql in Supabase SQL Editor.
-- This function creates a workspace, owner membership and Starter subscription
-- atomically for the currently authenticated user. It never accepts a user_id.

create or replace function public.create_workspace_for_current_user(workspace_name text)
returns uuid
language plpgsql
security definer
set search_path = public, auth, pg_temp
as $$
declare
  current_user_id uuid := auth.uid();
  new_workspace_id uuid;
  clean_name text := btrim(coalesce(workspace_name, ''));
begin
  if current_user_id is null then
    raise exception 'Authentication required' using errcode = '28000';
  end if;
  if length(clean_name) < 2 or length(clean_name) > 80 then
    raise exception 'Workspace name must be between 2 and 80 characters' using errcode = '22023';
  end if;
  if exists (select 1 from public.workspace_members where user_id = current_user_id) then
    raise exception 'This account already belongs to a workspace. Contact an administrator to add another.' using errcode = '23505';
  end if;

  insert into public.workspaces(name, owner_id)
  values (clean_name, current_user_id)
  returning id into new_workspace_id;

  insert into public.workspace_members(workspace_id, user_id, role)
  values (new_workspace_id, current_user_id, 'owner');

  insert into public.subscriptions(workspace_id, plan_key, billing_period, status)
  values (new_workspace_id, 'starter', 'monthly', 'pending');

  insert into public.usage_monthly(workspace_id, month_start)
  values (new_workspace_id, date_trunc('month', now())::date);

  insert into public.audit_logs(workspace_id, actor_id, action, entity_type, entity_id)
  values (new_workspace_id, current_user_id, 'workspace.created', 'workspace', new_workspace_id);

  return new_workspace_id;
end;
$$;

revoke all on function public.create_workspace_for_current_user(text) from public;
grant execute on function public.create_workspace_for_current_user(text) to authenticated;

-- A user may read their own profile; profile creation is handled by the auth trigger.
-- Do not grant anonymous access to workspace or customer data.

comment on function public.create_workspace_for_current_user(text) is
'Creates the first workspace, owner membership, pending Starter subscription, usage row and audit event for auth.uid().';
