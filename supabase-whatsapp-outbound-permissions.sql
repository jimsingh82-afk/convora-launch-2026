-- CONVORA outbound worker: explicit server-side inbox permissions.
-- Apply after supabase-schema.sql and supabase-message-write-lockdown.sql.
-- This migration does not grant browser roles any additional access.

begin;

grant select, insert, update on table public.conversations to service_role;
grant select, insert, update on table public.messages to service_role;

commit;
