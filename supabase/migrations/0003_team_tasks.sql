-- Team logins and tasks.
--
-- Roles: one admin (Nirvan) sees and changes everything. Employees sign in on
-- the same page but can only read the tasks assigned to them, change a task's
-- status and add updates to it. They cannot read prospects, clients, other
-- people's tasks or the team list, and cannot send email.
--
-- Accounts are created by the manage-team edge function (admin only), which
-- always creates employees. Nobody becomes admin from the app.

create table if not exists outbound.team_members (
  user_id uuid primary key references auth.users(id) on delete cascade,
  name text not null check (length(btrim(name)) between 1 and 60),
  username text not null unique check (username ~ '^[a-z0-9._-]{3,32}$'),
  role text not null default 'employee' check (role in ('admin', 'employee')),
  active boolean not null default true,
  created_at timestamptz not null default now()
);

-- The one admin is Nirvan's existing login. No other account becomes admin:
-- anyone else who needs access is added as an employee from the Team tab.
insert into outbound.team_members (user_id, name, username, role)
select u.id, 'Nirvan', 'nirvan.08', 'admin'
from auth.users u
where lower(u.email) = 'nirvan.08@nikos-outbound.local'
on conflict (user_id) do update set role = 'admin', active = true;

-- If this file was run before with the older carry-over, demote any other admin.
update outbound.team_members m
   set role = 'employee'
 where m.role = 'admin'
   and m.user_id <> (select u.id from auth.users u where lower(u.email) = 'nirvan.08@nikos-outbound.local');

-- There can only ever be one admin.
create unique index if not exists team_members_one_admin on outbound.team_members (role) where role = 'admin';

create or replace function outbound.my_role() returns text
  language sql stable security definer set search_path = '' as
$$ select m.role from outbound.team_members m where m.user_id = (select auth.uid()) and m.active $$;

create or replace function outbound.is_admin() returns boolean
  language sql stable security definer set search_path = '' as
$$ select coalesce((select outbound.my_role()) = 'admin', false) $$;

-- Existing policies on prospects, clients and meta, and the send-email
-- function, all check is_allowed(). From now on that means "is the admin".
create or replace function outbound.is_allowed() returns boolean
  language sql stable security definer set search_path = '' as
$$ select (select outbound.is_admin()) $$;

revoke all on function outbound.my_role() from public, anon;
revoke all on function outbound.is_admin() from public, anon;
grant execute on function outbound.my_role() to authenticated;
grant execute on function outbound.is_admin() to authenticated;

create table if not exists outbound.tasks (
  id uuid primary key default gen_random_uuid(),
  title text not null check (length(btrim(title)) between 1 and 200),
  details text not null default '',
  assigned_to uuid not null references outbound.team_members(user_id) on delete cascade,
  due date,
  priority text not null default 'Normal' check (priority in ('High', 'Normal', 'Low')),
  status text not null default 'To do' check (status in ('To do', 'In progress', 'Done')),
  -- Optional prospect this task is about. `contact` is a copy of the few
  -- fields the employee needs (company, owner, phone, city), so employees
  -- never need read access to the prospects table.
  prospect_id text,
  contact jsonb not null default '{}'::jsonb,
  -- [{at, by, kind: 'note' | 'status', note}], appended by the functions below.
  updates jsonb not null default '[]'::jsonb,
  created_by uuid default auth.uid() references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  done_at timestamptz
);
create index if not exists tasks_assigned_to_idx on outbound.tasks (assigned_to);

alter table outbound.team_members enable row level security;
alter table outbound.tasks enable row level security;

drop policy if exists "admin reads team" on outbound.team_members;
create policy "admin reads team" on outbound.team_members for select to authenticated
  using ((select outbound.is_admin()));
drop policy if exists "own row" on outbound.team_members;
create policy "own row" on outbound.team_members for select to authenticated
  using (user_id = (select auth.uid()));

drop policy if exists "admin manages tasks" on outbound.tasks;
create policy "admin manages tasks" on outbound.tasks for all to authenticated
  using ((select outbound.is_admin())) with check ((select outbound.is_admin()));
drop policy if exists "assignee reads own tasks" on outbound.tasks;
create policy "assignee reads own tasks" on outbound.tasks for select to authenticated
  using (assigned_to = (select auth.uid()) and (select outbound.my_role()) is not null);

-- Employees change their tasks only through these two functions, so they can
-- move the status and add notes but never edit the title, due date, contact
-- or someone else's task. The name on each update comes from the database.
create or replace function outbound.set_task_status(p_task uuid, p_status text) returns void
  language plpgsql security definer set search_path = '' as
$$
declare
  v_name text;
  v_old text;
begin
  if p_status not in ('To do', 'In progress', 'Done') then
    raise exception 'Unknown status' using errcode = '22023';
  end if;
  select m.name into v_name from outbound.team_members m where m.user_id = auth.uid() and m.active;
  if v_name is null then
    raise exception 'Not allowed' using errcode = '42501';
  end if;
  select t.status into v_old from outbound.tasks t
    where t.id = p_task and (t.assigned_to = auth.uid() or outbound.is_admin())
    for update;
  if not found then
    raise exception 'Not allowed' using errcode = '42501';
  end if;
  if v_old = p_status then
    return;
  end if;
  update outbound.tasks
     set status = p_status,
         updated_at = now(),
         done_at = case when p_status = 'Done' then now() else null end,
         updates = updates || jsonb_build_array(jsonb_build_object(
           'at', now(), 'by', v_name, 'kind', 'status', 'note', v_old || ' → ' || p_status))
   where id = p_task;
end
$$;

create or replace function outbound.add_task_update(p_task uuid, p_note text) returns void
  language plpgsql security definer set search_path = '' as
$$
declare
  v_name text;
  v_note text := btrim(coalesce(p_note, ''));
begin
  if length(v_note) not between 1 and 2000 then
    raise exception 'Write a note of up to 2000 characters' using errcode = '22023';
  end if;
  select m.name into v_name from outbound.team_members m where m.user_id = auth.uid() and m.active;
  if v_name is null then
    raise exception 'Not allowed' using errcode = '42501';
  end if;
  update outbound.tasks t
     set updates = t.updates || jsonb_build_array(jsonb_build_object(
           'at', now(), 'by', v_name, 'kind', 'note', 'note', v_note)),
         updated_at = now()
   where t.id = p_task and (t.assigned_to = auth.uid() or outbound.is_admin());
  if not found then
    raise exception 'Not allowed' using errcode = '42501';
  end if;
end
$$;

revoke all on function outbound.set_task_status(uuid, text) from public, anon;
revoke all on function outbound.add_task_update(uuid, text) from public, anon;
grant execute on function outbound.set_task_status(uuid, text) to authenticated;
grant execute on function outbound.add_task_update(uuid, text) to authenticated;

grant select on outbound.team_members to authenticated;
grant select, insert, update, delete on outbound.tasks to authenticated;
grant all on outbound.team_members, outbound.tasks to service_role;
