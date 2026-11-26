-- Screenshot proof for finished tasks.
--
-- Employees can only mark a task Done through complete_task(), which checks
-- that a screenshot has been uploaded into that task's folder in the private
-- `task-proofs` bucket. The admin can still mark tasks done without one.
-- Files live at task-proofs/<task id>/<random>.jpg; only the admin and the
-- person the task is assigned to can upload to or view a task's folder.

alter table outbound.tasks add column if not exists proof_path text;

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('task-proofs', 'task-proofs', false, 5242880, array['image/jpeg', 'image/png', 'image/webp'])
on conflict (id) do update
  set public = false,
      file_size_limit = excluded.file_size_limit,
      allowed_mime_types = excluded.allowed_mime_types;

-- True when the signed-in user may use this task's folder.
create or replace function outbound.can_use_task(p_task text) returns boolean
  language sql stable security definer set search_path = '' as
$$
  select exists (
    select 1 from outbound.tasks t
    where t.id::text = p_task
      and ((select outbound.is_admin())
           or (t.assigned_to = (select auth.uid()) and (select outbound.my_role()) is not null)))
$$;
revoke all on function outbound.can_use_task(text) from public, anon;
grant execute on function outbound.can_use_task(text) to authenticated;

drop policy if exists "task proofs: upload" on storage.objects;
create policy "task proofs: upload" on storage.objects for insert to authenticated
  with check (bucket_id = 'task-proofs' and outbound.can_use_task((storage.foldername(name))[1]));
drop policy if exists "task proofs: view" on storage.objects;
create policy "task proofs: view" on storage.objects for select to authenticated
  using (bucket_id = 'task-proofs' and outbound.can_use_task((storage.foldername(name))[1]));
drop policy if exists "task proofs: admin deletes" on storage.objects;
create policy "task proofs: admin deletes" on storage.objects for delete to authenticated
  using (bucket_id = 'task-proofs' and (select outbound.is_admin()));

-- Same as before, except employees can no longer choose Done here (they use
-- complete_task with a screenshot), and moving a task out of Done clears its
-- screenshot so finishing it again needs a new one.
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
  if p_status = 'Done' and not outbound.is_admin() then
    raise exception 'Add a screenshot to mark this task done' using errcode = '22023';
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
         proof_path = case when p_status = 'Done' then proof_path else null end,
         updates = updates || jsonb_build_array(jsonb_build_object(
           'at', now(), 'by', v_name, 'kind', 'status', 'note', v_old || ' → ' || p_status))
   where id = p_task;
end
$$;

create or replace function outbound.complete_task(p_task uuid, p_proof text) returns void
  language plpgsql security definer set search_path = '' as
$$
declare
  v_name text;
  v_old text;
begin
  select m.name into v_name from outbound.team_members m where m.user_id = auth.uid() and m.active;
  if v_name is null then
    raise exception 'Not allowed' using errcode = '42501';
  end if;
  if p_proof is null or split_part(p_proof, '/', 1) <> p_task::text or p_proof like '%..%' then
    raise exception 'That screenshot does not belong to this task' using errcode = '22023';
  end if;
  if not exists (select 1 from storage.objects o where o.bucket_id = 'task-proofs' and o.name = p_proof) then
    raise exception 'Upload the screenshot first' using errcode = '22023';
  end if;
  select t.status into v_old from outbound.tasks t
    where t.id = p_task and (t.assigned_to = auth.uid() or outbound.is_admin())
    for update;
  if not found then
    raise exception 'Not allowed' using errcode = '42501';
  end if;
  update outbound.tasks
     set status = 'Done',
         done_at = now(),
         updated_at = now(),
         proof_path = p_proof,
         updates = updates || jsonb_build_array(jsonb_build_object(
           'at', now(), 'by', v_name, 'kind', 'proof',
           'note', v_old || ' → Done, with screenshot', 'path', p_proof))
   where id = p_task;
end
$$;
revoke all on function outbound.complete_task(uuid, text) from public, anon;
grant execute on function outbound.complete_task(uuid, text) to authenticated;
