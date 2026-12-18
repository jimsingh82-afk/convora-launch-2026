-- CONVORA: recoverable, atomic WhatsApp webhook event claims.
-- Run AFTER supabase-upgrade-05.sql and supabase-inbox-hardening.sql.
-- This migration also enforces the full provider_message_id unique index required
-- by the webhook's PostgREST upsert. If duplicate non-null IDs exist, resolve them
-- before applying; index creation will stop safely. Source changes must be deployed
-- only after this migration is applied and staging retry/concurrency tests pass.

-- PostgREST upsert(onConflict: 'provider_message_id') requires a non-partial
-- unique index. Multiple NULL values remain permitted by PostgreSQL unique indexes.
drop index if exists public.messages_provider_message_id_idx;
create unique index if not exists messages_provider_message_id_global_uidx
  on public.messages(provider_message_id);

-- A connected WhatsApp phone-number ID must belong to at most one workspace.
-- This prevents ambiguous cross-tenant routing; resolve any existing duplicates
-- before applying this migration. Disconnected historical rows do not block reuse.
create unique index if not exists provider_connection_whatsapp_phone_connected_uidx
  on public.provider_connection_metadata(provider, external_phone_number_id)
  where provider = 'whatsapp_cloud'
    and connection_status = 'connected'
    and external_phone_number_id is not null;

alter table public.provider_webhook_events
  add column if not exists processing_started_at timestamptz,
  add column if not exists processing_token uuid;

create or replace function public.convora_claim_provider_webhook_event(
  p_provider text,
  p_event_key text,
  p_payload jsonb
)
returns table(event_id uuid, claim_token uuid)
language plpgsql
security definer
set search_path = public
as $$
declare
  v_token uuid := gen_random_uuid();
begin
  if p_provider <> 'whatsapp_cloud'
     or p_event_key is null
     or length(p_event_key) <> 64
     or p_payload is null then
    raise exception 'Invalid webhook event claim';
  end if;

  insert into public.provider_webhook_events(provider, event_key, payload, processing_status)
  values (p_provider, p_event_key, p_payload, 'received')
  on conflict (provider, event_key) do nothing;

  return query
  update public.provider_webhook_events as e
  set processing_status = 'processing',
      processing_started_at = now(),
      processing_token = v_token,
      processed_at = null,
      error_message = null
  where e.provider = p_provider
    and e.event_key = p_event_key
    and (
      e.processing_status in ('received', 'failed')
      or (
        e.processing_status = 'processing'
        and (
          e.processing_started_at is null
          or e.processing_started_at < now() - interval '5 minutes'
        )
      )
    )
  returning e.id, v_token;
end;
$$;

revoke all on function public.convora_claim_provider_webhook_event(text, text, jsonb) from public;
revoke all on function public.convora_claim_provider_webhook_event(text, text, jsonb) from anon, authenticated;
grant execute on function public.convora_claim_provider_webhook_event(text, text, jsonb) to service_role;

comment on function public.convora_claim_provider_webhook_event(text, text, jsonb) is
  'Atomically claims new/failed WhatsApp webhook events and reclaims expired five-minute processing leases; service-role only.';
