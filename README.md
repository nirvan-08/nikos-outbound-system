# Nikos outbound system

Finds and tracks customers for Nikos Technologies' shop-floor ERP (Indian CNC/VMC job shops).

- **`dashboard/index.html`**: the Manufacturer Pipeline dashboard. Prospects with status sub-tabs (New, Contacted, Replied, Meeting, Accepted, Denied), segment and fit scoring, a 4-question first-call check, Gmail sending with an in-page confirm, WhatsApp links with per-segment opening lines, a call log, and a separate Clients tab.
- **`lead-finder/PROMPT.md`**: the prompt the weekday scheduled task runs to add ~10 new qualified leads.
- **`docs/data-model.md`**: the fields each record holds.

## How it runs today

The page is published as a private claude.ai artifact. It relies on the claude.ai runtime (`window.claude`):

- `db` for prospects and clients (shared document store),
- `mcp` to call the viewer's Gmail connector (`send_message`).

Opened anywhere else (a plain browser, Cloudflare Pages), it shows "Open this page on claude.ai" and loads no data.

## Sign-in screen

`LOGIN_HASH` in `dashboard/index.html` is a placeholder. Set it to the SHA-256 hex of `username:password` (username lowercased), for example:

```sh
printf '%s' 'myuser:mypassword' | sha256sum
```

This screen is a convenience lock only. Real access control is the artifact's private sharing on claude.ai.

## Hosted version (Cloudflare Pages + Supabase)

`web/index.html` is the same dashboard wired to Supabase instead of the claude.ai runtime. Data lives in a locked `outbound` schema inside the ERP Supabase project (`supabase/migrations/`). ERP tables are not touched, and only users listed in `outbound.allowed_users` can read or write.

Cloudflare settings (Workers Builds or Pages). After connecting the repo, any push to `main` starts a build:

| Setting | Value |
| --- | --- |
| Build command | `node build.mjs` |
| Build output directory (Pages) | `web` |
| Deploy command (Workers) | `npx wrangler deploy` (uses `wrangler.jsonc`, which serves `web/`) |
| Build variable `SUPABASE_URL` | `https://ttjqlzrrlwnlcyovebvy.supabase.co` |
| Build variable `SUPABASE_ANON_KEY` | the project's publishable key (Supabase → Project Settings → API Keys) |

One-time Supabase setup:

1. Project Settings → Data API → Exposed schemas: add `outbound`.
2. Authentication → Users → Add user: email `<username>@nikos-outbound.local`, a password, tick Auto Confirm. The login page accepts the bare username.
3. Add that user's id to `outbound.allowed_users`, then apply the migrations in `supabase/migrations/` in order. `0003_team_tasks.sql` makes `nirvan.08@nikos-outbound.local` the one admin in `outbound.team_members` (a unique index allows only one admin). Everyone else is added as an employee from the Team tab.
4. Edge Function secrets for email: `GMAIL_USER` and `GMAIL_APP_PASSWORD` (a Google app password). Without them the page still offers "Open in Gmail".

Edge functions (`supabase/functions/`): `send-email` (admin only, sends after the in-page confirm), `manage-team` (admin only: creates employee logins, sets passwords, switches logins off) and `ingest-leads` (the lead finder's add-only endpoint, token checked against `outbound.ingest_tokens`). The lead finder prompt for this version is `lead-finder/PROMPT-supabase.md`.

## Team and tasks

Everyone signs in on the same page; `outbound.team_members` decides what they get.

- **Admin** (Nirvan): the full dashboard plus a **Tasks** tab (give tasks, see every update) and a **Team** tab (add employees, reset passwords, switch logins off). Only the admin can read prospects or clients, or send email.
- **Employee**: a **My work** screen with only their own tasks. They can start a task, mark it done and add updates. A task can be about a prospect; the employee then sees a copy of its company, owner, phone and city, never the pipeline itself.

To finish a task an employee must attach a screenshot. It goes to the private `task-proofs` storage bucket under the task's id, and `complete_task` refuses to mark the task Done unless that file is there (`0004_task_proofs.sql`). Reopening a task clears its screenshot. The admin sees the screenshot on the task and can mark tasks done without one.

The database enforces this (row-level security plus the `set_task_status`, `add_task_update` and `complete_task` functions, and storage policies on the bucket), so it holds even if someone calls the API directly. The Team tab only ever creates employees; the admin role is set in SQL.
