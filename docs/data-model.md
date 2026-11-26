# Data model

The dashboard keeps its data in the artifact's document store (`window.claude.use("db")`).

## `prospects/<slug>`
| Field | Notes |
|---|---|
| company, owner, title | Owner / MD is the target contact |
| email, phone, address, city, state, country, website | |
| industry | What they make / machine |
| segment | `1 · Tender CNC shop`, `2 · Auto component`, `3 · Tool room / die & mould`, `4 · Machinery components`, `5 · Aerospace`, `Skip` |
| fit, fitReason | Strong / Good / Medium / Low / Skip |
| qualify, qualifyScore | `{cnc, staff10, gst, tendersOrJobWork}` yes/no/unknown; 2+ yes = good lead |
| niche, nicheSource | `true` for mid-size (₹1–150 Cr) manufacturers found outside IndiaMART (MCA filings, SIDM, EEPC). Shown under "Niche prospects" while status is New. |
| revenue | Estimated annual revenue, ₹ crore range |
| employees, machines, factorySize, yearEst, legalStatus, tenderBuyers | |
| status | New, Contacted, Replied, Meeting, Accepted, Denied |
| lastContacted, dateAdded | ISO dates |
| activity[] | `{type: email|call|status, at, ...}` log |
| source, sourceSite, notes | Where the data came from and what is estimated |

## `clients/<slug>`
company, contact, email, phone, city, state, industry, revenue, employees, product, value (₹ per month), health (Onboarding / Active / At risk / Paused / Churned), start, renewal, notes, activity[].

## `meta/finder`
`{lastRun, added, total, note}` written by the lead finder after each run.

## Hosted version: team and tasks (`supabase/migrations/0003_team_tasks.sql`)

### `outbound.team_members`
user_id (auth user), name, username, role (`admin` / `employee`), active. Created by the `manage-team` edge function. A switched-off member is banned in Auth and loses all data access.

### `outbound.tasks`
| Field | Notes |
|---|---|
| title, details | What needs doing |
| assigned_to | team member's user_id |
| due, priority | priority is High / Normal / Low |
| status | To do, In progress, Done; `done_at` set when Done |
| prospect_id, contact | Optional prospect; `contact` copies company, owner, title, phone, city, state, industry for the employee |
| proof_path | Screenshot sent when an employee finished it: `task-proofs/<task id>/<random>.jpg` in Storage (`0004_task_proofs.sql`). Cleared when the task is reopened |
| updates[] | `{at, by, kind: note|status|proof, note, path?}`, appended by `add_task_update` / `set_task_status` / `complete_task` |
| created_by, created_at, updated_at | |
