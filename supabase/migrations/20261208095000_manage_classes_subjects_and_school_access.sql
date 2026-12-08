begin;

alter table public.schools
  add column if not exists access_enabled boolean not null default true;

create or replace function public.is_admin()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from public.profiles p
    join public.schools s on s.id = p.school_id
    where p.id = (select auth.uid())
      and p.role in ('owner', 'admin')
      and s.access_enabled
  );
$$;

create or replace function public.has_staff_access()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from public.profiles p
    join public.schools s on s.id = p.school_id
    where p.id = (select auth.uid())
      and p.role in ('owner', 'admin', 'teacher')
      and s.access_enabled
  );
$$;

drop policy if exists "admins can edit own school classes" on public.school_classes;
create policy "admins can edit own school classes"
on public.school_classes
for update to authenticated
using (school_id = (select public.current_school_id()) and (select public.is_admin()))
with check (school_id = (select public.current_school_id()) and (select public.is_admin()));

drop policy if exists "admins can delete own school subjects" on public.school_subjects;
create policy "admins can delete own school subjects"
on public.school_subjects
for delete to authenticated
using (school_id = (select public.current_school_id()) and (select public.is_admin()));

grant update (name) on public.school_classes to authenticated;
grant delete on public.school_subjects to authenticated;

revoke update on public.schools from authenticated;
grant update (name, postal_address, locality, ward, sub_county, county, grading_rubric)
  on public.schools to authenticated;

create or replace function public.rename_school_subject(
  target_subject_id uuid,
  new_name text
)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor_school_id uuid;
  old_name text;
  target_section_id text;
  updated_results integer;
begin
  actor_school_id := public.current_school_id();
  if actor_school_id is null or not public.is_admin() then
    raise exception 'Only an active school administrator can edit subjects.' using errcode = '42501';
  end if;
  if length(btrim(new_name)) not between 1 and 100 then
    raise exception 'Enter a subject name between 1 and 100 characters.' using errcode = '22023';
  end if;

  select name, section_id
  into old_name, target_section_id
  from public.school_subjects
  where id = target_subject_id
    and school_id = actor_school_id
  for update;
  if not found then
    raise exception 'That subject was not found in your school.' using errcode = 'P0002';
  end if;

  update public.school_subjects
  set name = btrim(new_name)
  where id = target_subject_id
    and school_id = actor_school_id;

  update public.school_results r
  set subject = btrim(new_name)
  from public.school_students st
  join public.school_classes c
    on c.id = st.class_id
   and c.school_id = st.school_id
  where r.student_id = st.id
    and r.school_id = st.school_id
    and st.school_id = actor_school_id
    and c.section_id = target_section_id
    and lower(r.subject) = lower(old_name);

  get diagnostics updated_results = row_count;
  return updated_results;
end;
$$;

revoke all on function public.rename_school_subject(uuid, text) from public, anon;
grant execute on function public.rename_school_subject(uuid, text) to authenticated;

create or replace function public.delete_school_class_if_empty(target_class_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  actor_school_id uuid;
  locked_class_id uuid;
begin
  actor_school_id := public.current_school_id();
  if actor_school_id is null or not public.is_admin() then
    raise exception 'Only an active school administrator can delete classes.' using errcode = '42501';
  end if;

  select id
  into locked_class_id
  from public.school_classes
  where id = target_class_id
    and school_id = actor_school_id
  for update;
  if not found then
    raise exception 'That class was not found in your school.' using errcode = 'P0002';
  end if;

  if exists (
    select 1
    from public.school_students
    where class_id = target_class_id
      and school_id = actor_school_id
  ) then
    raise exception 'Move or remove all learners before deleting this class.' using errcode = '23503';
  end if;

  delete from public.school_classes
  where id = target_class_id
    and school_id = actor_school_id;
end;
$$;

revoke all on function public.delete_school_class_if_empty(uuid) from public, anon;
grant execute on function public.delete_school_class_if_empty(uuid) to authenticated;

commit;
