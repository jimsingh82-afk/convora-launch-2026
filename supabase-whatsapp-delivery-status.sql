-- CONVORA WhatsApp delivery receipt support.
-- Run after supabase-inbox-hardening.sql; test on staging before production.

alter table public.messages
  add column if not exists provider_status_at timestamptz,
  add column if not exists provider_error_code text,
  add column if not exists provider_error_message text;

create index if not exists messages_provider_status_at_idx
  on public.messages(provider_message_id, provider_status_at desc)
  where provider_message_id is not null;

comment on column public.messages.provider_status_at is
'Timestamp of the latest accepted WhatsApp provider delivery status.';
comment on column public.messages.provider_error_code is
'Sanitized provider error code for failed WhatsApp delivery.';
comment on column public.messages.provider_error_message is
'Sanitized provider error description; do not store secrets or full webhook payloads.';
