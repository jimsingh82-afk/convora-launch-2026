-- CONVORA read-only preflight for WhatsApp/inbox hardening migrations.
-- Run AFTER supabase-upgrade-05.sql and BEFORE supabase-inbox-hardening.sql.
-- This script performs SELECT/DO checks only; it does not modify application data.
-- Run on a staging project first. Resolve reported duplicates before continuing.

do $preflight$
begin
  if to_regclass('public.messages') is null
     or to_regclass('public.conversations') is null
     or to_regclass('public.contacts') is null
     or to_regclass('public.provider_connection_metadata') is null
     or to_regclass('public.provider_webhook_events') is null then
    raise exception 'Preflight failed: one or more prerequisite tables are missing. Apply base schema and Upgrade 05 first.';
  end if;

  if not exists (
    select 1 from information_schema.columns
    where table_schema = 'public' and table_name = 'provider_connection_metadata'
      and column_name = 'connection_status'
  ) or not exists (
    select 1 from information_schema.columns
    where table_schema = 'public' and table_name = 'provider_connection_metadata'
      and column_name = 'external_phone_number_id'
  ) then
    raise exception 'Preflight failed: provider connection columns are missing.';
  end if;

  if exists (
    select 1 from public.messages
    where provider_message_id is not null
    group by provider_message_id
    having count(*) > 1
  ) then
    raise exception 'Preflight failed: duplicate non-null messages.provider_message_id values exist. Resolve duplicates before creating the global unique index.';
  end if;

  if exists (
    select 1 from public.conversations
    where status in ('open','pending') and contact_id is not null
    group by workspace_id, contact_id, channel
    having count(*) > 1
  ) then
    raise exception 'Preflight failed: duplicate active conversations exist for a workspace/contact/channel. Resolve them before inbox hardening.';
  end if;

  if exists (
    select 1
    from public.provider_connection_metadata
    where provider = 'whatsapp_cloud'
      and connection_status = 'connected'
      and external_phone_number_id is not null
    group by provider, external_phone_number_id
    having count(*) > 1
  ) then
    raise exception 'Preflight failed: a connected WhatsApp phone-number ID is assigned more than once. Resolve duplicates before hardening.';
  end if;

  if exists (
    select 1
    from public.conversations c
    join public.contacts ct on ct.id = c.contact_id
    where c.workspace_id <> ct.workspace_id
  ) then
    raise exception 'Preflight failed: conversations reference contacts in another workspace.';
  end if;

  if exists (
    select 1
    from public.messages m
    join public.conversations c on c.id = m.conversation_id
    where m.workspace_id <> c.workspace_id
  ) then
    raise exception 'Preflight failed: messages reference conversations in another workspace.';
  end if;
end;
$preflight$;

select
  'PASS' as result,
  'Read-only WhatsApp staging preflight completed. Safe to review the next migration on staging.' as detail;
