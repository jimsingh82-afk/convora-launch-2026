-- CONVORA tenant-integrity hardening.
-- Run after supabase-membership-hardening.sql.
-- Prevent cross-workspace references in conversations and messages.

-- Fail safely before installing triggers if existing rows are inconsistent.
do $$
begin
  if exists (
    select 1 from public.conversations c
    join public.contacts ct on ct.id = c.contact_id
    where c.workspace_id <> ct.workspace_id
  ) then
    raise exception 'Tenant integrity migration stopped: conversations reference contacts in another workspace. Repair these rows first.';
  end if;

  if exists (
    select 1 from public.messages m
    join public.conversations c on c.id = m.conversation_id
    where m.workspace_id <> c.workspace_id
  ) then
    raise exception 'Tenant integrity migration stopped: messages reference conversations in another workspace. Repair these rows first.';
  end if;
end;
$$;

create or replace function public.enforce_conversation_tenant_integrity()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
begin
  if new.contact_id is not null and not exists (
    select 1 from public.contacts ct
    where ct.id = new.contact_id
      and ct.workspace_id = new.workspace_id
  ) then
    raise exception 'Conversation contact must belong to the same workspace'
      using errcode = '23514';
  end if;

  if new.assigned_to is not null and not exists (
    select 1 from public.workspace_members wm
    where wm.workspace_id = new.workspace_id
      and wm.user_id = new.assigned_to
  ) then
    raise exception 'Conversation assignee must be a member of the same workspace'
      using errcode = '23514';
  end if;

  return new;
end;
$$;

create or replace function public.enforce_message_tenant_integrity()
returns trigger
language plpgsql
security definer
set search_path = public, pg_temp
as $$
begin
  if not exists (
    select 1 from public.conversations c
    where c.id = new.conversation_id
      and c.workspace_id = new.workspace_id
  ) then
    raise exception 'Message conversation must belong to the same workspace'
      using errcode = '23514';
  end if;

  if new.sent_by is not null and not exists (
    select 1 from public.workspace_members wm
    where wm.workspace_id = new.workspace_id
      and wm.user_id = new.sent_by
  ) then
    raise exception 'Message sender must be a member of the same workspace'
      using errcode = '23514';
  end if;

  return new;
end;
$$;

drop trigger if exists conversations_tenant_integrity on public.conversations;
create trigger conversations_tenant_integrity
before insert or update of workspace_id, contact_id, assigned_to
on public.conversations
for each row execute procedure public.enforce_conversation_tenant_integrity();

drop trigger if exists messages_tenant_integrity on public.messages;
create trigger messages_tenant_integrity
before insert or update of workspace_id, conversation_id, sent_by
on public.messages
for each row execute procedure public.enforce_message_tenant_integrity();

revoke all on function public.enforce_conversation_tenant_integrity() from public, anon, authenticated;
revoke all on function public.enforce_message_tenant_integrity() from public, anon, authenticated;

comment on function public.enforce_conversation_tenant_integrity() is
'Ensures conversation contacts and assignees belong to the same workspace.';
comment on function public.enforce_message_tenant_integrity() is
'Ensures messages, conversations and senders belong to the same workspace.';
