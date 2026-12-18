-- CONVORA Team Inbox assignment and status controls.
-- Run after supabase-membership-hardening.sql and supabase-tenant-integrity.sql.
-- Replaces broad client-side conversation writes with audited, role-checked RPCs.

-- Workspace teammates may see each other's display names for assignment.
drop policy if exists "profiles self read" on public.profiles;
drop policy if exists "profiles workspace team read" on public.profiles;
create policy "profiles workspace team read"
on public.profiles
for select to authenticated
using (
  id = auth.uid()
  or exists (
    select 1
    from public.workspace_members mine
    join public.workspace_members teammate
      on teammate.workspace_id = mine.workspace_id
    where mine.user_id = auth.uid()
      and teammate.user_id = profiles.id
  )
);

-- Remove broad direct UPDATE permission: assignment must go through the
-- audited RPC below. Conversation reads remain covered by member SELECT RLS.
drop policy if exists "conversation team manage" on public.conversations;
drop policy if exists "conversation managers update" on public.conversations;

create index if not exists conversations_workspace_assignee_status_idx
on public.conversations(workspace_id, assigned_to, status);

create or replace function public.convora_assign_conversation(
  p_workspace_id uuid,
  p_conversation_id uuid,
  p_assignee_id uuid default null
)
returns uuid
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  actor_role text;
  previous_assignee uuid;
begin
  if auth.uid() is null then
    raise exception 'Authentication required' using errcode = '28000';
  end if;

  select wm.role into actor_role
  from public.workspace_members wm
  where wm.workspace_id = p_workspace_id
    and wm.user_id = auth.uid();

  if actor_role is null then
    raise exception 'Workspace membership required' using errcode = '42501';
  end if;
  if actor_role not in ('owner','admin','manager') then
    raise exception 'Only workspace owners, admins and managers can assign conversations' using errcode = '42501';
  end if;

  if p_assignee_id is not null and not exists (
    select 1 from public.workspace_members target
    where target.workspace_id = p_workspace_id
      and target.user_id = p_assignee_id
      and target.role = 'agent'
  ) then
    raise exception 'Assignee must be an agent in this workspace' using errcode = '23514';
  end if;

  select c.assigned_to into previous_assignee
  from public.conversations c
  where c.id = p_conversation_id
    and c.workspace_id = p_workspace_id
  for update;

  if not found then
    raise exception 'Conversation not found in this workspace' using errcode = 'P0002';
  end if;

  update public.conversations
  set assigned_to = p_assignee_id
  where id = p_conversation_id
    and workspace_id = p_workspace_id;

  insert into public.audit_logs(workspace_id, actor_id, action, entity_type, entity_id, details)
  values (
    p_workspace_id, auth.uid(),
    case when p_assignee_id is null then 'conversation.unassigned' else 'conversation.assigned' end,
    'conversation', p_conversation_id,
    jsonb_build_object('previous_assignee_id', previous_assignee, 'assignee_id', p_assignee_id)
  );

  return p_assignee_id;
end;
$$;

create or replace function public.convora_set_conversation_status(
  p_workspace_id uuid,
  p_conversation_id uuid,
  p_status text
)
returns text
language plpgsql
security definer
set search_path = public, pg_temp
as $$
declare
  actor_role text;
  current_assignee uuid;
  previous_status text;
begin
  if auth.uid() is null then
    raise exception 'Authentication required' using errcode = '28000';
  end if;
  if p_status is null or p_status not in ('open','pending','resolved','closed') then
    raise exception 'Invalid conversation status' using errcode = '22023';
  end if;

  select wm.role into actor_role
  from public.workspace_members wm
  where wm.workspace_id = p_workspace_id
    and wm.user_id = auth.uid();

  if actor_role is null then
    raise exception 'Workspace membership required' using errcode = '42501';
  end if;
  if actor_role not in ('owner','admin','manager','agent') then
    raise exception 'This workspace role cannot update conversations' using errcode = '42501';
  end if;

  select c.assigned_to, c.status
  into current_assignee, previous_status
  from public.conversations c
  where c.id = p_conversation_id
    and c.workspace_id = p_workspace_id
  for update;

  if not found then
    raise exception 'Conversation not found in this workspace' using errcode = 'P0002';
  end if;
  if actor_role = 'agent'
     and current_assignee is not null
     and current_assignee <> auth.uid() then
    raise exception 'Agents can update only unassigned conversations or conversations assigned to them' using errcode = '42501';
  end if;

  update public.conversations
  set status = p_status
  where id = p_conversation_id
    and workspace_id = p_workspace_id;

  insert into public.audit_logs(workspace_id, actor_id, action, entity_type, entity_id, details)
  values (
    p_workspace_id, auth.uid(), 'conversation.status_changed',
    'conversation', p_conversation_id,
    jsonb_build_object('previous_status', previous_status, 'status', p_status)
  );

  return p_status;
end;
$$;

revoke all on function public.convora_assign_conversation(uuid, uuid, uuid) from public, anon;
revoke all on function public.convora_set_conversation_status(uuid, uuid, text) from public, anon;
grant execute on function public.convora_assign_conversation(uuid, uuid, uuid) to authenticated;
grant execute on function public.convora_set_conversation_status(uuid, uuid, text) to authenticated;

comment on function public.convora_assign_conversation(uuid, uuid, uuid) is
'Assigns or unassigns a workspace conversation; only owners/admins/managers may assign, and only workspace agents may be assignees. Writes an audit event.';
comment on function public.convora_set_conversation_status(uuid, uuid, text) is
'Updates conversation status for workspace members; agents may change only unassigned or self-assigned conversations. Writes an audit event.';
