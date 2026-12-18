-- CONVORA shared inbox integrity and idempotency.
-- Run after supabase-tenant-integrity.sql; test on a staging project first.

-- Existing duplicate active threads must be reviewed rather than silently merged.
do $$
begin
  if exists (
    select 1
    from public.conversations
    where status in ('open','pending')
      and contact_id is not null
    group by workspace_id, contact_id, channel
    having count(*) > 1
  ) then
    raise exception 'Inbox migration stopped: duplicate open/pending conversations exist for a workspace contact and channel. Resolve them before retrying.';
  end if;
end;
$$;

-- A contact can have historical closed threads, but only one active thread per
-- workspace/contact/channel. This also protects against concurrent webhook retries.
create unique index if not exists conversations_one_active_thread_uidx
on public.conversations(workspace_id, contact_id, channel)
where contact_id is not null and status in ('open','pending');

-- Replace the earlier partial index with a full unique index. NULL remains allowed
-- for locally-created messages and providers that do not issue IDs.
drop index if exists public.messages_provider_message_id_idx;
create unique index if not exists messages_provider_message_id_global_uidx
on public.messages(provider_message_id);

comment on index public.conversations_one_active_thread_uidx is
'Prevents duplicate active inbox threads for the same workspace contact and channel.';
comment on index public.messages_provider_message_id_global_uidx is
'Prevents duplicate ingestion of the same provider message ID.';
