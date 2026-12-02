-- schema_v77: "Llegit i entès" (lectura i comprensió) i pla d'acollida.
--
-- La supervisió assigna una tècnica/protocol, una safata o una targeta de
-- preferència a equips o persones; cadascú confirma "He llegit i entès" la
-- versió publicada. Serveix d'evidència de formació (ISO 9001 §7.2/§7.5,
-- acreditació de centres, JCI). Instriq no certifica: registra.
--
-- Versió nova: qui aprova decideix si cal tornar-la a llegir. Per defecte sí;
-- si es marca "canvi menor" (mark_version_minor, abans d'aprovar), les
-- confirmacions anteriors continuen valent. Una confirmació val si el seu
-- version_number >= la darrera versió aprovada NO menor. Així no cal tocar els
-- RPC d'aprovació (v47).
--
-- Pla d'acollida: llista de continguts que s'assigna a una persona nova; els
-- seus elements entren a la mateixa llista de "Pendent de llegir".
--
-- ref_type: 'group_document' | 'tray' | 'preference_card'.

alter table group_document_versions add column if not exists minor_change boolean not null default false;
alter table tray_versions add column if not exists minor_change boolean not null default false;
alter table preference_card_versions add column if not exists minor_change boolean not null default false;

-- ---------------------------------------------------------------- taules

create table if not exists reading_assignments (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references organizations(id) on delete cascade,
  workspace_id uuid references workspaces(id) on delete cascade,
  ref_type text not null check (ref_type in ('group_document', 'tray', 'preference_card')),
  ref_id uuid not null,
  team_id uuid references teams(id) on delete cascade,
  user_id uuid references auth.users(id) on delete cascade,
  due_date date,
  assigned_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  check ((team_id is null) <> (user_id is null))
);
create unique index if not exists reading_assignments_team_uq on reading_assignments (ref_type, ref_id, team_id) where team_id is not null;
create unique index if not exists reading_assignments_user_uq on reading_assignments (ref_type, ref_id, user_id) where user_id is not null;
create index if not exists reading_assignments_org_idx on reading_assignments (organization_id);

create table if not exists reading_confirmations (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references organizations(id) on delete cascade,
  ref_type text not null check (ref_type in ('group_document', 'tray', 'preference_card')),
  ref_id uuid not null,
  version_id uuid not null,
  version_number int not null,
  user_id uuid not null references auth.users(id) on delete cascade,
  confirmed_at timestamptz not null default now(),
  unique (user_id, ref_type, ref_id, version_number)
);
create index if not exists reading_confirmations_ref_idx on reading_confirmations (ref_type, ref_id);

create table if not exists onboarding_plans (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references organizations(id) on delete cascade,
  name text not null,
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now()
);

create table if not exists onboarding_plan_items (
  plan_id uuid not null references onboarding_plans(id) on delete cascade,
  ref_type text not null check (ref_type in ('group_document', 'tray', 'preference_card')),
  ref_id uuid not null,
  position int not null default 0,
  primary key (plan_id, ref_type, ref_id)
);

create table if not exists onboarding_plan_assignments (
  plan_id uuid not null references onboarding_plans(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  due_date date,
  assigned_by uuid references auth.users(id) on delete set null,
  assigned_at timestamptz not null default now(),
  primary key (plan_id, user_id)
);

-- ---------------------------------------------------------------- helpers

-- Supervisa a nivell d'organització: admin, o approver en algun espai
-- (directament o a través d'un equip).
create or replace function my_is_org_supervisor()
returns boolean
language sql
security definer
stable
set search_path = public
as $$
  select my_is_hospital_admin()
    or exists (select 1 from workspace_members wm join workspaces w on w.id = wm.workspace_id
               where wm.user_id = auth.uid() and wm.role = 'approver' and w.organization_id = my_hospital_id())
    or exists (select 1 from team_members tm
               join workspace_team_roles wtr on wtr.team_id = tm.team_id
               join workspaces w on w.id = wtr.workspace_id
               where tm.user_id = auth.uid() and wtr.role = 'approver' and w.organization_id = my_hospital_id())
$$;

-- Dades del contingut: organització, espai, versió publicada, títol i la
-- versió mínima que ha d'haver confirmat qui llegeix. Ús intern (no
-- exposada: retorna títols sense comprovar organització).
create or replace function reading_ref(
  p_ref_type text, p_ref_id uuid,
  out organization_id uuid, out workspace_id uuid, out published_version_id uuid,
  out version_number int, out title text, out min_version int, out approved_at timestamptz)
language plpgsql
stable
security definer
set search_path = public
as $$
begin
  if p_ref_type = 'group_document' then
    select d.organization_id, d.workspace_id, d.published_version_id, v.version_number, v.title, v.approved_at
      into organization_id, workspace_id, published_version_id, version_number, title, approved_at
    from group_documents d left join group_document_versions v on v.id = d.published_version_id
    where d.id = p_ref_id;
    select coalesce(max(v.version_number), 1) into min_version from group_document_versions v
    where v.document_id = p_ref_id and v.approved_at is not null and not v.minor_change;
  elsif p_ref_type = 'tray' then
    select t.organization_id, t.workspace_id, t.published_version_id, v.version_number, v.name, v.approved_at
      into organization_id, workspace_id, published_version_id, version_number, title, approved_at
    from trays t left join tray_versions v on v.id = t.published_version_id
    where t.id = p_ref_id;
    select coalesce(max(v.version_number), 1) into min_version from tray_versions v
    where v.tray_id = p_ref_id and v.approved_at is not null and not v.minor_change;
  elsif p_ref_type = 'preference_card' then
    select c.organization_id, c.workspace_id, c.published_version_id, v.version_number, v.procedure_name, v.approved_at
      into organization_id, workspace_id, published_version_id, version_number, title, approved_at
    from preference_cards c left join preference_card_versions v on v.id = c.published_version_id
    where c.id = p_ref_id;
    select coalesce(max(v.version_number), 1) into min_version from preference_card_versions v
    where v.card_id = p_ref_id and v.approved_at is not null and not v.minor_change;
  else
    raise exception 'Tipus de contingut no vàlid: %', p_ref_type;
  end if;
end;
$$;
revoke all on function reading_ref(text, uuid) from public, anon, authenticated;

-- Qui ha de llegir què: assignació directa, per equip o per pla d'acollida.
create or replace function reading_targets(p_organization_id uuid)
returns table (user_id uuid, ref_type text, ref_id uuid, due_date date, via text)
language sql
stable
security definer
set search_path = public
as $$
  select a.user_id, a.ref_type, a.ref_id, a.due_date, null::text
    from reading_assignments a
    where a.organization_id = p_organization_id and a.user_id is not null
  union all
  select tm.user_id, a.ref_type, a.ref_id, a.due_date, t.name
    from reading_assignments a
    join teams t on t.id = a.team_id
    join team_members tm on tm.team_id = a.team_id
    where a.organization_id = p_organization_id
  union all
  select pa.user_id, i.ref_type, i.ref_id, pa.due_date, p.name
    from onboarding_plan_assignments pa
    join onboarding_plans p on p.id = pa.plan_id
    join onboarding_plan_items i on i.plan_id = pa.plan_id
    where p.organization_id = p_organization_id
$$;
revoke all on function reading_targets(uuid) from public, anon, authenticated;

create or replace function _reading_state(p_confirmed int, p_min int)
returns text
language sql
immutable
as $$
  select case when p_confirmed is null then 'pending'
              when p_confirmed >= p_min then 'ok'
              else 'outdated' end
$$;

-- ---------------------------------------------------------------- RLS

alter table reading_assignments enable row level security;
alter table reading_confirmations enable row level security;
alter table onboarding_plans enable row level security;
alter table onboarding_plan_items enable row level security;
alter table onboarding_plan_assignments enable row level security;

drop policy if exists reading_assignments_select on reading_assignments;
create policy reading_assignments_select on reading_assignments
  for select using (organization_id = my_hospital_id());

drop policy if exists reading_confirmations_select on reading_confirmations;
create policy reading_confirmations_select on reading_confirmations
  for select using (user_id = auth.uid() or (organization_id = my_hospital_id() and my_is_org_supervisor()));

drop policy if exists onboarding_plans_select on onboarding_plans;
create policy onboarding_plans_select on onboarding_plans
  for select using (organization_id = my_hospital_id());

drop policy if exists onboarding_plan_items_select on onboarding_plan_items;
create policy onboarding_plan_items_select on onboarding_plan_items
  for select using (exists (select 1 from onboarding_plans p where p.id = plan_id and p.organization_id = my_hospital_id()));

drop policy if exists onboarding_plan_assignments_select on onboarding_plan_assignments;
create policy onboarding_plan_assignments_select on onboarding_plan_assignments
  for select using (user_id = auth.uid()
    or (my_is_org_supervisor() and exists (select 1 from onboarding_plans p where p.id = plan_id and p.organization_id = my_hospital_id())));

-- Cap policy d'insert/update/delete: tot passa pels RPC de sota.

-- ---------------------------------------------------------------- RPC

-- Abans d'aprovar: marcar la versió en revisió com a "canvi menor" (no cal
-- tornar-la a llegir) o desmarcar-la.
create or replace function mark_version_minor(p_ref_type text, p_version_id uuid, p_minor boolean)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_workspace_id uuid;
begin
  if p_ref_type = 'group_document' then
    select d.workspace_id into v_workspace_id from group_document_versions v join group_documents d on d.id = v.document_id
    where v.id = p_version_id and v.status = 'in_review';
  elsif p_ref_type = 'tray' then
    select t.workspace_id into v_workspace_id from tray_versions v join trays t on t.id = v.tray_id
    where v.id = p_version_id and v.status = 'in_review';
  elsif p_ref_type = 'preference_card' then
    select c.workspace_id into v_workspace_id from preference_card_versions v join preference_cards c on c.id = v.card_id
    where v.id = p_version_id and v.status = 'in_review';
  else
    raise exception 'Tipus de contingut no vàlid';
  end if;
  if v_workspace_id is null then
    raise exception 'Versió no vàlida o no està en revisió';
  end if;
  if coalesce(my_workspace_role(v_workspace_id) not in ('approver', 'administrator'), true) then
    raise exception 'Només qui aprova en aquest espai pot fer-ho';
  end if;
  if p_ref_type = 'group_document' then
    update group_document_versions set minor_change = p_minor where id = p_version_id;
  elsif p_ref_type = 'tray' then
    update tray_versions set minor_change = p_minor where id = p_version_id;
  else
    update preference_card_versions set minor_change = p_minor where id = p_version_id;
  end if;
end;
$$;

create or replace function assign_reading(
  p_ref_type text, p_ref_id uuid, p_team_ids uuid[], p_user_ids uuid[], p_due_date date default null)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  r record;
begin
  select * into r from reading_ref(p_ref_type, p_ref_id);
  if r.organization_id is null or r.organization_id <> my_hospital_id() then
    raise exception 'Contingut no trobat';
  end if;
  if coalesce(my_workspace_role(r.workspace_id) not in ('approver', 'administrator'), true) then
    raise exception 'Només qui aprova en aquest espai pot assignar lectures';
  end if;
  if r.published_version_id is null then
    raise exception 'Encara no té cap versió publicada';
  end if;

  insert into reading_assignments (organization_id, workspace_id, ref_type, ref_id, team_id, due_date, assigned_by)
  select r.organization_id, r.workspace_id, p_ref_type, p_ref_id, t.id, p_due_date, auth.uid()
  from teams t where t.id = any (coalesce(p_team_ids, '{}')) and t.organization_id = r.organization_id
  on conflict do nothing;

  insert into reading_assignments (organization_id, workspace_id, ref_type, ref_id, user_id, due_date, assigned_by)
  select r.organization_id, r.workspace_id, p_ref_type, p_ref_id, p.id, p_due_date, auth.uid()
  from profiles p where p.id = any (coalesce(p_user_ids, '{}')) and p.organization_id = r.organization_id
  on conflict do nothing;

  perform log_audit_event(
    r.organization_id, 'reading_assigned', 'reading', p_ref_id, r.workspace_id,
    jsonb_build_object('ref_type', p_ref_type, 'title', r.title,
                       'team_ids', to_jsonb(coalesce(p_team_ids, '{}')),
                       'user_ids', to_jsonb(coalesce(p_user_ids, '{}')),
                       'due_date', p_due_date));
end;
$$;

create or replace function unassign_reading(p_ref_type text, p_ref_id uuid, p_team_id uuid, p_user_id uuid)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  r record;
begin
  select * into r from reading_ref(p_ref_type, p_ref_id);
  if r.organization_id is null or r.organization_id <> my_hospital_id()
     or coalesce(my_workspace_role(r.workspace_id) not in ('approver', 'administrator'), true) then
    raise exception 'No autoritzat';
  end if;
  delete from reading_assignments
  where ref_type = p_ref_type and ref_id = p_ref_id
    and (team_id = p_team_id or user_id = p_user_id);
end;
$$;

create or replace function confirm_reading(p_ref_type text, p_ref_id uuid)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  r record;
begin
  select * into r from reading_ref(p_ref_type, p_ref_id);
  if r.organization_id is null or r.organization_id <> my_hospital_id()
     or my_workspace_role(r.workspace_id) is null then
    raise exception 'No autoritzat';
  end if;
  if r.published_version_id is null then
    raise exception 'Encara no té cap versió publicada';
  end if;
  insert into reading_confirmations (organization_id, ref_type, ref_id, version_id, version_number, user_id)
  values (r.organization_id, p_ref_type, p_ref_id, r.published_version_id, r.version_number, auth.uid())
  on conflict do nothing;
  perform log_audit_event(
    r.organization_id, 'reading_confirmed', 'reading', p_ref_id, r.workspace_id,
    jsonb_build_object('ref_type', p_ref_type, 'title', r.title, 'version_number', r.version_number));
end;
$$;

-- El que em toca llegir (pendent o d'una versió antiga).
create or replace function my_pending_readings()
returns table (ref_type text, ref_id uuid, title text, workspace_id uuid, due_date date, via text, state text)
language sql
stable
security definer
set search_path = public
as $$
  with mine as (
    select t.ref_type, t.ref_id, min(t.due_date) as due_date, string_agg(distinct t.via, ', ') as via
    from reading_targets(my_hospital_id()) t
    where t.user_id = auth.uid()
    group by t.ref_type, t.ref_id
  )
  select m.ref_type, m.ref_id, r.title, r.workspace_id, m.due_date, m.via,
         _reading_state(c.v, r.min_version)
  from mine m
  cross join lateral reading_ref(m.ref_type, m.ref_id) r
  left join lateral (select max(rc.version_number) as v from reading_confirmations rc
                     where rc.user_id = auth.uid() and rc.ref_type = m.ref_type and rc.ref_id = m.ref_id) c on true
  where r.published_version_id is not null
    and _reading_state(c.v, r.min_version) <> 'ok'
  order by m.due_date nulls last, r.title
$$;

-- Estat d'un contingut per a la fitxa: si me l'han assignat i què he confirmat.
create or replace function my_reading_state(p_ref_type text, p_ref_id uuid)
returns table (assigned boolean, confirmed_version int, confirmed_at timestamptz, min_version int, published_version int, state text)
language sql
stable
security definer
set search_path = public
as $$
  select
    exists (select 1 from reading_targets(my_hospital_id()) t
            where t.user_id = auth.uid() and t.ref_type = p_ref_type and t.ref_id = p_ref_id),
    c.version_number, c.confirmed_at, r.min_version, r.version_number,
    _reading_state(c.version_number, r.min_version)
  from reading_ref(p_ref_type, p_ref_id) r
  left join lateral (select rc.version_number, rc.confirmed_at from reading_confirmations rc
                     where rc.user_id = auth.uid() and rc.ref_type = p_ref_type and rc.ref_id = p_ref_id
                     order by rc.version_number desc limit 1) c on true
  where r.organization_id = my_hospital_id()
$$;

-- Supervisió: una fila per persona assignada.
create or replace function reading_status(p_ref_type text, p_ref_id uuid)
returns table (user_id uuid, display_name text, via text, due_date date,
               confirmed_version int, confirmed_at timestamptz, state text)
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  r record;
begin
  select * into r from reading_ref(p_ref_type, p_ref_id);
  if r.organization_id is null or r.organization_id <> my_hospital_id()
     or coalesce(my_workspace_role(r.workspace_id) not in ('approver', 'administrator'), true) then
    raise exception 'No autoritzat';
  end if;
  return query
    with people as (
      select t.user_id, string_agg(distinct coalesce(t.via, '—'), ', ') as via, min(t.due_date) as due_date
      from reading_targets(r.organization_id) t
      where t.ref_type = p_ref_type and t.ref_id = p_ref_id
      group by t.user_id
    )
    select p.user_id, pr.display_name, p.via, p.due_date, c.version_number, c.confirmed_at,
           _reading_state(c.version_number, r.min_version)
    from people p
    left join profiles pr on pr.id = p.user_id
    left join lateral (select rc.version_number, rc.confirmed_at from reading_confirmations rc
                       where rc.user_id = p.user_id and rc.ref_type = p_ref_type and rc.ref_id = p_ref_id
                       order by rc.version_number desc limit 1) c on true
    order by 7 desc, pr.display_name;
end;
$$;

-- ---------------------------------------------------------------- acollida

create or replace function save_onboarding_plan(p_plan_id uuid, p_name text, p_items jsonb)
returns uuid
language plpgsql
security definer
set search_path = public
as $$
declare
  v_id uuid := p_plan_id;
  v_item jsonb;
  v_pos int := 0;
  r record;
begin
  if not my_is_org_supervisor() then
    raise exception 'Només la supervisió pot gestionar plans d''acollida';
  end if;
  if coalesce(trim(p_name), '') = '' then
    raise exception 'Cal un nom';
  end if;
  if v_id is null then
    insert into onboarding_plans (organization_id, name, created_by)
    values (my_hospital_id(), trim(p_name), auth.uid()) returning id into v_id;
  else
    update onboarding_plans set name = trim(p_name)
    where id = v_id and organization_id = my_hospital_id();
    if not found then raise exception 'Pla no trobat'; end if;
    delete from onboarding_plan_items where plan_id = v_id;
  end if;
  for v_item in select * from jsonb_array_elements(coalesce(p_items, '[]'::jsonb)) loop
    select * into r from reading_ref(v_item->>'ref_type', (v_item->>'ref_id')::uuid);
    if r.organization_id is distinct from my_hospital_id() then
      raise exception 'Contingut no vàlid al pla';
    end if;
    insert into onboarding_plan_items (plan_id, ref_type, ref_id, position)
    values (v_id, v_item->>'ref_type', (v_item->>'ref_id')::uuid, v_pos)
    on conflict do nothing;
    v_pos := v_pos + 1;
  end loop;
  return v_id;
end;
$$;

create or replace function delete_onboarding_plan(p_plan_id uuid)
returns void
language plpgsql
security definer
set search_path = public
as $$
begin
  if not my_is_org_supervisor() then
    raise exception 'No autoritzat';
  end if;
  delete from onboarding_plans where id = p_plan_id and organization_id = my_hospital_id();
end;
$$;

create or replace function assign_onboarding_plan(p_plan_id uuid, p_user_id uuid, p_due_date date default null)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_name text;
begin
  if not my_is_org_supervisor() then
    raise exception 'No autoritzat';
  end if;
  select name into v_name from onboarding_plans where id = p_plan_id and organization_id = my_hospital_id();
  if v_name is null then raise exception 'Pla no trobat'; end if;
  if not exists (select 1 from profiles where id = p_user_id and organization_id = my_hospital_id()) then
    raise exception 'Aquesta persona no és del grup';
  end if;
  insert into onboarding_plan_assignments (plan_id, user_id, due_date, assigned_by)
  values (p_plan_id, p_user_id, p_due_date, auth.uid())
  on conflict (plan_id, user_id) do update set due_date = excluded.due_date;
  perform log_audit_event(
    my_hospital_id(), 'onboarding_plan_assigned', 'onboarding_plan', p_plan_id, null,
    jsonb_build_object('name', v_name, 'user_ids', jsonb_build_array(p_user_id), 'due_date', p_due_date));
end;
$$;

create or replace function unassign_onboarding_plan(p_plan_id uuid, p_user_id uuid)
returns void
language plpgsql
security definer
set search_path = public
as $$
begin
  if not my_is_org_supervisor() then
    raise exception 'No autoritzat';
  end if;
  delete from onboarding_plan_assignments a
  using onboarding_plans p
  where a.plan_id = p.id and p.organization_id = my_hospital_id()
    and a.plan_id = p_plan_id and a.user_id = p_user_id;
end;
$$;

-- Progrés de cada persona del pla: quants continguts té al dia.
create or replace function onboarding_progress(p_plan_id uuid)
returns table (user_id uuid, display_name text, due_date date, assigned_at timestamptz, done int, total int)
language sql
stable
security definer
set search_path = public
as $$
  select a.user_id, pr.display_name, a.due_date, a.assigned_at,
    (select count(*)::int from onboarding_plan_items i
       cross join lateral reading_ref(i.ref_type, i.ref_id) r
       where i.plan_id = a.plan_id
         and _reading_state((select max(rc.version_number) from reading_confirmations rc
                             where rc.user_id = a.user_id and rc.ref_type = i.ref_type and rc.ref_id = i.ref_id),
                            r.min_version) = 'ok'),
    (select count(*)::int from onboarding_plan_items i where i.plan_id = a.plan_id)
  from onboarding_plan_assignments a
  join onboarding_plans p on p.id = a.plan_id
  left join profiles pr on pr.id = a.user_id
  where a.plan_id = p_plan_id and p.organization_id = my_hospital_id() and my_is_org_supervisor()
  order by a.assigned_at desc
$$;

-- ---------------------------------------------------------------- permisos

do $$
declare f text;
begin
  foreach f in array array[
    'my_is_org_supervisor()',
    'mark_version_minor(text, uuid, boolean)',
    'assign_reading(text, uuid, uuid[], uuid[], date)',
    'unassign_reading(text, uuid, uuid, uuid)',
    'confirm_reading(text, uuid)',
    'my_pending_readings()',
    'my_reading_state(text, uuid)',
    'reading_status(text, uuid)',
    'save_onboarding_plan(uuid, text, jsonb)',
    'delete_onboarding_plan(uuid)',
    'assign_onboarding_plan(uuid, uuid, date)',
    'unassign_onboarding_plan(uuid, uuid)',
    'onboarding_progress(uuid)'
  ] loop
    execute format('revoke all on function %s from public, anon', f);
    execute format('grant execute on function %s to authenticated', f);
  end loop;
end $$;
