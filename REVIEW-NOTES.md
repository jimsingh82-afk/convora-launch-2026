# CONVORA Upgrade 05 — file comparison and review

## Source comparison
The two uploaded archives `CONVORA-development-upgrade-05(1).zip` and `CONVORA-development-upgrade-05(2).zip` have identical SHA-256 hashes and identical extracted file contents. This bundle keeps one copy; no source version was discarded.

## Checks performed
- Extracted all eight original project files successfully.
- Checked all four inline JavaScript blocks in `index.html` with `node --check`; all passed syntax checking.
- Reviewed the Upgrade 05 migration against the base schema. The referenced workspace, conversation, message, membership, subscription, usage and audit columns exist in the supplied schema.
- Reviewed the webhook scaffold and setup documentation.

## Important limitations
- These checks are static only. The SQL has not been run against your Supabase project, and the Edge Function has not been deployed or tested against Meta.
- Run the SQL files only in the documented order and first in a test project or after a backup.
- Upgrade 05 is an integration foundation, not a live WhatsApp marketing service. The webhook stores verified events but does not yet create inbox messages or send replies. AI, invitations and payments are not active.
- Do not put Supabase service-role keys, Meta app secrets, or WhatsApp access tokens in `index.html` or browser storage. Keep them in server-side/Edge Function secrets.
