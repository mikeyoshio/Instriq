-- schema_v78: revisió de seguretat (desembre 2026).
--
-- Cada punt s'ha reproduït atacant una rèplica local de les migracions amb
-- usuaris de dos centres. Tot és idempotent i no cal actualitzar cap app ja
-- instal·lada. Després d'executar-lo: `npx supabase functions deploy send-push`.

-- ================================================================ 1. Accés

-- Qualsevol, fins i tot sense compte, podia escriure a l'auditoria i, amb
-- això, enviar notificacions amb el text que volgués. v31 ho revocava de
-- PUBLIC, però Supabase dona el permís directament a anon/authenticated
-- (mateix error que v35 va corregir a la resta).
revoke all on function log_audit_event(uuid, text, text, uuid, uuid, jsonb) from public, anon, authenticated;
revoke all on function _private_content_status(text, uuid) from public, anon, authenticated;

-- Sense el codi de verificació en dos passos, aquests ajudants responen com
-- si no hi hagués centre ni rol: així queden protegits tots els RPC que en
-- depenen, no només les taules (v71).
create or replace function my_hospital_id()
returns uuid
language sql
security definer
stable
set search_path = public
as $$
  select organization_id from profiles where id = auth.uid() and mfa_satisfied()
$$;

create or replace function my_is_hospital_admin()
returns boolean
language sql
security definer
stable
set search_path = public
as $$
  select coalesce((select is_admin and organization_id is not null and mfa_satisfied()
                   from profiles where id = auth.uid()), false)
$$;

create or replace function my_is_editorial_board()
returns boolean
language sql
security definer
stable
set search_path = public
as $$
  select coalesce((select level = 'editorial_board' and status = 'active' and mfa_satisfied()
                   from contributor_profiles where user_id = auth.uid()), false)
$$;

create or replace function my_is_reviewer_or_above()
returns boolean
language sql
security definer
stable
set search_path = public
as $$
  select coalesce((select level in ('reviewer', 'editorial_board') and status = 'active' and mfa_satisfied()
                   from contributor_profiles where user_id = auth.uid()), false)
$$;

create or replace function my_is_active_contributor()
returns boolean
language sql
security definer
stable
set search_path = public
as $$
  select coalesce((select status = 'active' and mfa_satisfied()
                   from contributor_profiles where user_id = auth.uid()), false)
$$;

-- Una persona expulsada conservava l'accés: sense centre, my_hospital_id() és
-- NULL i `<>` amb NULL no talla. Ara `is distinct from`.
create or replace function my_workspace_role(p_workspace_id uuid)
returns text
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  v_organization_id uuid;
  v_role text;
begin
  select organization_id into v_organization_id from workspaces where id = p_workspace_id;
  if v_organization_id is null or v_organization_id is distinct from my_hospital_id() then
    return null;
  end if;
  if my_is_hospital_admin() then
    return 'administrator';
  end if;
  -- El rol més alt entre el directe i els dels equips.
  select r.role into v_role from (
    select wm.role from workspace_members wm
    where wm.workspace_id = p_workspace_id and wm.user_id = auth.uid()
    union all
    select wtr.role from workspace_team_roles wtr
    join team_members tm on tm.team_id = wtr.team_id
    where wtr.workspace_id = p_workspace_id and tm.user_id = auth.uid()
  ) r
  order by case r.role when 'approver' then 3 when 'editor' then 2 else 1 end desc
  limit 1;
  return v_role;
end;
$$;

-- Un compte nou es podia donar d'alta com a administrador de qualsevol
-- centre: la guarda només mirava els UPDATE del perfil, no l'INSERT.
create or replace function guard_profile_privilege_columns()
returns trigger
language plpgsql
set search_path = public
as $$
begin
  if coalesce(current_setting('app.bypass_profile_guard', true), '') = 'on' then
    return new;
  end if;
  if tg_op = 'INSERT' then
    if new.organization_id is not null or coalesce(new.is_admin, false) then
      raise exception 'No es pot triar grup ni rol en crear el perfil.';
    end if;
  elsif new.is_admin is distinct from old.is_admin or new.organization_id is distinct from old.organization_id then
    raise exception 'No es pot modificar is_admin ni organization_id directament -- cal fer-ho a través de les funcions autoritzades (registrar/unir-se a un grup, promoure/treure admin, expulsar un membre).';
  end if;
  return new;
end;
$$;
drop trigger if exists profiles_guard_privilege_columns on profiles;
create trigger profiles_guard_privilege_columns
before insert or update on profiles
for each row execute function guard_profile_privilege_columns();

-- L'administració d'un centre es podia posar sola en una cadena d'hospitals
-- (i llegir-ne el contingut publicat) canviant group_id sense el codi.
create or replace function guard_organization_owner_column()
returns trigger
language plpgsql
set search_path = public
as $$
begin
  if new.owner_id is distinct from old.owner_id
     and coalesce(current_setting('app.bypass_organization_owner_guard', true), '') <> 'on' then
    raise exception 'No es pot modificar owner_id directament -- cal fer-ho a traves de transfer_hospital_ownership().';
  end if;
  if new.group_id is distinct from old.group_id and current_user in ('anon', 'authenticated') then
    raise exception 'No es pot canviar de grup d''hospitals directament.';
  end if;
  return new;
end;
$$;

-- En sortir d'un centre es treuen equips, rols i lectures pendents. Les
-- confirmacions de lectura es conserven: són l'evidència del centre.
create or replace function cleanup_membership_on_org_change()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  delete from team_members tm using teams t
    where t.id = tm.team_id and tm.user_id = old.id and t.organization_id = old.organization_id;
  delete from workspace_members wm using workspaces w
    where w.id = wm.workspace_id and wm.user_id = old.id and w.organization_id = old.organization_id;
  delete from reading_assignments ra
    where ra.user_id = old.id and ra.organization_id = old.organization_id;
  delete from onboarding_plan_assignments oa using onboarding_plans p
    where p.id = oa.plan_id and oa.user_id = old.id and p.organization_id = old.organization_id;
  return null;
end;
$$;
revoke all on function cleanup_membership_on_org_change() from public, anon, authenticated;
drop trigger if exists profiles_cleanup_membership on profiles;
create trigger profiles_cleanup_membership
after update of organization_id on profiles
for each row when (old.organization_id is not null and new.organization_id is distinct from old.organization_id)
execute function cleanup_membership_on_org_change();

-- Restes de sortides anteriors (i de persones d'altres centres).
delete from team_members tm using teams t
  where t.id = tm.team_id
    and not exists (select 1 from profiles p where p.id = tm.user_id and p.organization_id = t.organization_id);
delete from workspace_members wm using workspaces w
  where w.id = wm.workspace_id
    and not exists (select 1 from profiles p where p.id = wm.user_id and p.organization_id = w.organization_id);
delete from reading_assignments ra
  where ra.user_id is not null
    and not exists (select 1 from profiles p where p.id = ra.user_id and p.organization_id = ra.organization_id);
delete from onboarding_plan_assignments oa using onboarding_plans op
  where op.id = oa.plan_id
    and not exists (select 1 from profiles p where p.id = oa.user_id and p.organization_id = op.organization_id);

-- ============================================================ 2. Aprovació

-- Targetes de preferència: una persona editora podia canviar una versió
-- publicada o publicar-ne una sense aprovació. Mateixes regles que els
-- protocols; la casella «validada pel cirurgià» sobre la publicada continua
-- funcionant (el trigger de sota no deixa tocar res més).
drop policy if exists preference_card_versions_select on preference_card_versions;
create policy preference_card_versions_select on preference_card_versions
  for select using (exists (
    select 1 from preference_cards pc
    where pc.id = card_id and my_workspace_role(pc.workspace_id) is not null
      and (status = 'published' or author_id = auth.uid()
           or my_workspace_role(pc.workspace_id) in ('approver', 'administrator'))));

drop policy if exists preference_card_versions_insert on preference_card_versions;
create policy preference_card_versions_insert on preference_card_versions
  for insert with check (status = 'draft' and author_id = auth.uid() and exists (
    select 1 from preference_cards pc
    where pc.id = card_id and my_workspace_role(pc.workspace_id) in ('editor', 'approver', 'administrator')));

drop policy if exists preference_card_versions_update on preference_card_versions;
create policy preference_card_versions_update on preference_card_versions
  for update using (((status = 'draft' and author_id = auth.uid()) or status = 'published') and exists (
    select 1 from preference_cards pc
    where pc.id = card_id and my_workspace_role(pc.workspace_id) in ('editor', 'approver', 'administrator')));

drop policy if exists cards_update_role on preference_cards;
create policy cards_update_role on preference_cards
  for update using (my_workspace_role(workspace_id) in ('approver', 'administrator'));

-- Camps que només escriuen els RPC (que s'executen com a propietari i, per
-- tant, passen de llarg): qui aprova, quan, la revisió clínica, «canvi menor»
-- i quina versió és la publicada.
create or replace function guard_version_columns()
returns trigger
language plpgsql
set search_path = public
as $$
begin
  if current_user not in ('anon', 'authenticated') then
    return new;
  end if;
  if tg_op = 'UPDATE' and old.status <> 'draft' then
    if (to_jsonb(new) - 'validated_by_surgeon') is distinct from (to_jsonb(old) - 'validated_by_surgeon') then
      raise exception 'Aquesta versió ja no és un esborrany: crea''n una de nova.';
    end if;
    return new;
  end if;
  if new.status is distinct from 'draft' then
    raise exception 'Cal enviar la versió a revisió i que algú l''aprovi.';
  end if;
  return jsonb_populate_record(new, jsonb_build_object(
    'approved_by', null, 'approved_at', null, 'minor_change', false,
    'clinically_reviewed_by', null, 'clinically_reviewed_at', null, 'clinical_review_notes', null));
end;
$$;

create or replace function guard_published_version()
returns trigger
language plpgsql
set search_path = public
as $$
begin
  if current_user in ('anon', 'authenticated')
     and new.published_version_id is distinct from
         (case when tg_op = 'UPDATE' then old.published_version_id end) then
    raise exception 'La versió publicada només canvia quan s''aprova.';
  end if;
  return new;
end;
$$;

do $$
declare t text;
begin
  foreach t in array array['group_document_versions', 'tray_versions', 'preference_card_versions',
    'custom_instrument_versions', 'instrument_sterilization_method_versions', 'instrument_technical_info_versions',
    'public_document_versions', 'public_tray_versions', 'public_instrument_versions'] loop
    execute format('drop trigger if exists guard_version_columns on %I', t);
    execute format('create trigger guard_version_columns before insert or update on %I for each row execute function guard_version_columns()', t);
  end loop;
  foreach t in array array['group_documents', 'trays', 'preference_cards', 'custom_instruments',
    'instrument_sterilization_methods', 'instrument_technical_info',
    'public_documents', 'public_trays', 'public_instruments'] loop
    execute format('drop trigger if exists guard_published_version on %I', t);
    execute format('create trigger guard_published_version before insert or update on %I for each row execute function guard_published_version()', t);
  end loop;
end $$;

-- Fotos de la comunitat: surten al catàleg de tothom, però les podia aprovar
-- (i veure pendents) l'administració de qualsevol centre, i un centre el crea
-- qualsevol. Passa a revisors i Consell Editorial.
drop policy if exists catalog_community_photos_select on catalog_community_photos;
create policy catalog_community_photos_select on catalog_community_photos
  for select using (status = 'approved' or submitted_by = auth.uid() or my_is_reviewer_or_above());
drop policy if exists catalog_community_photos_select on storage.objects;
create policy catalog_community_photos_select on storage.objects
  for select using (bucket_id = 'catalog-community-photos' and (
    my_is_reviewer_or_above()
    or exists (select 1 from catalog_community_photos ccp
               where ccp.photo_path = storage.objects.name
                 and (ccp.status = 'approved' or ccp.submitted_by = auth.uid()))));
drop policy if exists catalog_community_photos_delete on storage.objects;
create policy catalog_community_photos_delete on storage.objects
  for delete using (bucket_id = 'catalog-community-photos' and my_is_reviewer_or_above());

-- ================================================== 3. Llegit i entès (v77)

create or replace function reading_targets(p_organization_id uuid)
returns table (user_id uuid, ref_type text, ref_id uuid, due_date date, via text)
language sql
stable
security definer
set search_path = public
as $$
  select a.user_id, a.ref_type, a.ref_id, a.due_date, null::text
    from reading_assignments a
    join profiles pr on pr.id = a.user_id and pr.organization_id = p_organization_id
    where a.organization_id = p_organization_id
  union all
  select tm.user_id, a.ref_type, a.ref_id, a.due_date, t.name
    from reading_assignments a
    join teams t on t.id = a.team_id
    join team_members tm on tm.team_id = a.team_id
    join profiles pr on pr.id = tm.user_id and pr.organization_id = p_organization_id
    where a.organization_id = p_organization_id
  union all
  select pa.user_id, i.ref_type, i.ref_id, pa.due_date, p.name
    from onboarding_plan_assignments pa
    join onboarding_plans p on p.id = pa.plan_id
    join onboarding_plan_items i on i.plan_id = pa.plan_id
    join profiles pr on pr.id = pa.user_id and pr.organization_id = p_organization_id
    where p.organization_id = p_organization_id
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
  v_team_ids uuid[];
  v_user_ids uuid[];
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

  -- Només equips i persones del mateix centre; són també els que s'apunten a
  -- l'auditoria, d'on surt la notificació.
  select coalesce(array_agg(t.id), '{}') into v_team_ids
  from teams t where t.id = any (p_team_ids) and t.organization_id = r.organization_id;
  select coalesce(array_agg(p.id), '{}') into v_user_ids
  from profiles p where p.id = any (p_user_ids) and p.organization_id = r.organization_id;

  insert into reading_assignments (organization_id, workspace_id, ref_type, ref_id, team_id, due_date, assigned_by)
  select r.organization_id, r.workspace_id, p_ref_type, p_ref_id, x, p_due_date, auth.uid()
  from unnest(v_team_ids) x
  on conflict do nothing;

  insert into reading_assignments (organization_id, workspace_id, ref_type, ref_id, user_id, due_date, assigned_by)
  select r.organization_id, r.workspace_id, p_ref_type, p_ref_id, x, p_due_date, auth.uid()
  from unnest(v_user_ids) x
  on conflict do nothing;

  perform log_audit_event(
    r.organization_id, 'reading_assigned', 'reading', p_ref_id, r.workspace_id,
    jsonb_build_object('ref_type', p_ref_type, 'title', r.title,
                       'team_ids', to_jsonb(v_team_ids),
                       'user_ids', to_jsonb(v_user_ids),
                       'due_date', p_due_date));
end;
$$;

-- La versió que tenia davant qui confirma: si mentrestant se n'ha publicat
-- una altra, es refusa. Les apps antigues no l'envien i funcionen igual.
drop function if exists confirm_reading(text, uuid);
create or replace function confirm_reading(p_ref_type text, p_ref_id uuid, p_expected_version int default null)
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
  if p_expected_version is not null and p_expected_version <> r.version_number then
    raise exception 'S''ha publicat una versió nova. Torna a obrir el document i llegeix-la abans de confirmar.';
  end if;
  insert into reading_confirmations (organization_id, ref_type, ref_id, version_id, version_number, user_id)
  values (r.organization_id, p_ref_type, p_ref_id, r.published_version_id, r.version_number, auth.uid())
  on conflict do nothing;
  if not found then return; end if; -- ja confirmada: no es torna a apuntar
  perform log_audit_event(
    r.organization_id, 'reading_confirmed', 'reading', p_ref_id, r.workspace_id,
    jsonb_build_object('ref_type', p_ref_type, 'title', r.title, 'version_number', r.version_number));
end;
$$;
revoke all on function confirm_reading(text, uuid, int) from public, anon;
grant execute on function confirm_reading(text, uuid, int) to authenticated;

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
    and my_workspace_role(r.workspace_id) is not null
    and _reading_state(c.v, r.min_version) <> 'ok'
  order by m.due_date nulls last, r.title
$$;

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
    and my_workspace_role(r.workspace_id) is not null
$$;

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
  join profiles pr on pr.id = a.user_id and pr.organization_id = p.organization_id
  where a.plan_id = p_plan_id and p.organization_id = my_hospital_id() and my_is_org_supervisor()
  order by a.assigned_at desc
$$;

drop policy if exists reading_assignments_select on reading_assignments;
create policy reading_assignments_select on reading_assignments
  for select using (user_id = auth.uid() or (organization_id = my_hospital_id() and my_is_org_supervisor()));
drop policy if exists onboarding_plans_select on onboarding_plans;
create policy onboarding_plans_select on onboarding_plans
  for select using (organization_id = my_hospital_id() and my_is_org_supervisor());
-- onboarding_plan_items_select mira onboarding_plans: queda igual de limitada.

-- Bloc 2 de v71, per a les taules creades després.
do $$
declare t record;
begin
  for t in
    select c.relname from pg_class c join pg_namespace n on n.oid = c.relnamespace
    where n.nspname = 'public' and c.relkind in ('r', 'p') and c.relrowsecurity
  loop
    execute format('drop policy if exists mfa_required on public.%I', t.relname);
    execute format(
      'create policy mfa_required on public.%I as restrictive for all to authenticated '
      'using ((select public.mfa_satisfied())) with check ((select public.mfa_satisfied()))',
      t.relname);
  end loop;
end $$;

-- ================================================== 4. Funcions que fallaven

-- «column reference "id" is ambiguous»: crear un centre, unir-s'hi amb codi,
-- acceptar una invitació i veure el progrés d'un equip fallaven sempre. A
-- més, review_community_photo passa a revisors (punt 2). Es modifica la
-- definició que hi hagi a la base de dades, sense tocar permisos.
do $$
declare f record; d text;
begin
  for f in select p.oid, p.proname from pg_proc p
    where p.pronamespace = 'public'::regnamespace
      and p.proname in ('register_hospital', 'join_hospital_with_code', 'accept_invitation', 'team_learning_progress')
      and p.prosrc not like '%#variable_conflict%'
  loop
    execute replace(pg_get_functiondef(f.oid), 'AS $function$', E'AS $function$\n#variable_conflict use_column');
  end loop;

  select pg_get_functiondef(p.oid) into d from pg_proc p
    where p.pronamespace = 'public'::regnamespace and p.proname = 'review_community_photo';
  if d not like '%my_is_reviewer_or_above()%' then
    d := replace(d, 'not exists (select 1 from profiles where id = auth.uid() and is_admin = true)', 'not my_is_reviewer_or_above()');
    if d not like '%my_is_reviewer_or_above()%' then
      raise exception 'review_community_photo no és com s''esperava: revisa-la a mà';
    end if;
    execute d;
  end if;
end $$;

-- Dues versions amb els mateixos paràmetres: l'API no sabia quina triar i no
-- es registrava cap vista ni cerca. Queda la de v74.
drop function if exists record_usage_event(text, text, text, text);

-- Eliminar el compte (RGPD i Google Play) fallava per a qui hagués creat o
-- aprovat targetes, esterilització, incidències, agenda…: aquestes columnes
-- passen a quedar buides. owner_id no: abans cal traspassar el centre.
do $$
declare c record;
begin
  for c in
    select con.conname, con.conrelid::regclass as tbl, a.attname
    from pg_constraint con
    join pg_attribute a on a.attrelid = con.conrelid and a.attnum = con.conkey[1]
    where con.contype = 'f' and con.connamespace = 'public'::regnamespace
      and con.confrelid = 'auth.users'::regclass and con.confdeltype in ('a', 'r')
      and array_length(con.conkey, 1) = 1 and not a.attnotnull and a.attname <> 'owner_id'
  loop
    execute format('alter table %s drop constraint %I, add constraint %I foreign key (%I) references auth.users(id) on delete set null',
      c.tbl, c.conname, c.conname, c.attname);
  end loop;
end $$;
-- I l'auditoria d'un centre que s'elimina se'n va amb ell.
alter table audit_log drop constraint if exists audit_log_organization_id_fkey;
alter table audit_log drop constraint if exists audit_log_hospital_id_fkey;
alter table audit_log add constraint audit_log_organization_id_fkey
  foreign key (organization_id) references organizations(id) on delete cascade;
alter table audit_log drop constraint if exists audit_log_workspace_id_fkey;
alter table audit_log add constraint audit_log_workspace_id_fkey
  foreign key (workspace_id) references workspaces(id) on delete set null;

create or replace function delete_my_account()
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_owned_organization_id uuid;
begin
  if not mfa_satisfied() then
    raise exception 'Cal el codi de verificació en dos passos.';
  end if;
  select id into v_owned_organization_id from organizations where owner_id = auth.uid();
  if v_owned_organization_id is not null then
    if exists (select 1 from profiles where organization_id = v_owned_organization_id and id <> auth.uid()) then
      raise exception 'Eres propietaria/o de un grupo con más miembros. Transfiere la propiedad antes de eliminar tu cuenta.';
    end if;
    -- Sense ningú més al grup: s'esborra també el grup, amb tot el contingut.
    perform set_config('app.bypass_profile_guard', 'on', true);
    delete from organizations where id = v_owned_organization_id;
  end if;
  delete from auth.users where id = auth.uid();
end;
$$;

-- L'exportació de dades (RGPD) fallava sempre des de v22 (columnes que ja no
-- existeixen) i no incloïa les lectures ni els reports. En crear una taula
-- amb una columna d'usuari, afegiu-la aquí.
create or replace function export_my_account_data()
returns json
language plpgsql
security definer
set search_path = public
as $$
declare
  v_result json;
begin
  if not mfa_satisfied() then
    raise exception 'Cal el codi de verificació en dos passos.';
  end if;
  select json_build_object(
    'profile', (
      select json_build_object(
        'display_name', p.display_name,
        'organization_name', o.name,
        'is_admin', p.is_admin,
        'is_owner', o.owner_id = p.id,
        'created_at', p.created_at,
        'quiz_best_scores', p.quiz_best_scores
      )
      from profiles p
      left join organizations o on o.id = p.organization_id
      where p.id = auth.uid()
    ),
    'workspace_roles', (
      select coalesce(json_agg(json_build_object(
        'workspace', w.name,
        'role', wm.role
      )), '[]'::json)
      from workspace_members wm
      join workspaces w on w.id = wm.workspace_id
      where wm.user_id = auth.uid()
    ),
    'documents_authored', (
      select coalesce(json_agg(json_build_object(
        'kind', gd.kind,
        'workspace', w.name,
        'title', gdv.title,
        'status', gdv.status,
        'version_number', gdv.version_number,
        'created_at', gdv.created_at
      )), '[]'::json)
      from group_document_versions gdv
      join group_documents gd on gd.id = gdv.document_id
      join workspaces w on w.id = gd.workspace_id
      where gdv.author_id = auth.uid()
    ),
    'documents_approved', (
      select coalesce(json_agg(json_build_object(
        'kind', gd.kind,
        'workspace', w.name,
        'title', gdv.title,
        'version_number', gdv.version_number,
        'approved_at', gdv.approved_at
      )), '[]'::json)
      from group_document_versions gdv
      join group_documents gd on gd.id = gdv.document_id
      join workspaces w on w.id = gd.workspace_id
      where gdv.approved_by = auth.uid()
    ),
    'preference_cards_authored', (
      select coalesce(json_agg(json_build_object(
        'workspace', w.name,
        'surgeon_name', s.name,
        'procedure_name', pcv.procedure_name,
        'status', pcv.status,
        'version_number', pcv.version_number,
        'created_at', pcv.created_at
      )), '[]'::json)
      from preference_card_versions pcv
      join preference_cards pc on pc.id = pcv.card_id
      join workspaces w on w.id = pc.workspace_id
      left join surgeons s on s.id = pcv.surgeon_id
      where pcv.author_id = auth.uid()
    ),
    'preference_cards_approved', (
      select coalesce(json_agg(json_build_object(
        'workspace', w.name,
        'procedure_name', pcv.procedure_name,
        'version_number', pcv.version_number,
        'approved_at', pcv.approved_at
      )), '[]'::json)
      from preference_card_versions pcv
      join preference_cards pc on pc.id = pcv.card_id
      join workspaces w on w.id = pc.workspace_id
      where pcv.approved_by = auth.uid()
    ),
    'trays_authored', (
      select coalesce(json_agg(json_build_object(
        'workspace', w.name,
        'name', tv.name,
        'status', tv.status,
        'version_number', tv.version_number,
        'created_at', tv.created_at
      )), '[]'::json)
      from tray_versions tv
      join trays t on t.id = tv.tray_id
      join workspaces w on w.id = t.workspace_id
      where tv.author_id = auth.uid()
    ),
    'trays_approved', (
      select coalesce(json_agg(json_build_object(
        'workspace', w.name,
        'name', tv.name,
        'version_number', tv.version_number,
        'approved_at', tv.approved_at
      )), '[]'::json)
      from tray_versions tv
      join trays t on t.id = tv.tray_id
      join workspaces w on w.id = t.workspace_id
      where tv.approved_by = auth.uid()
    ),
    'custom_instruments_authored', (
      select coalesce(json_agg(json_build_object(
        'workspace', w.name,
        'name', civ.name,
        'status', civ.status,
        'version_number', civ.version_number,
        'created_at', civ.created_at
      )), '[]'::json)
      from custom_instrument_versions civ
      join custom_instruments ci on ci.id = civ.custom_instrument_id
      join workspaces w on w.id = ci.workspace_id
      where civ.author_id = auth.uid()
    ),
    'custom_instruments_approved', (
      select coalesce(json_agg(json_build_object(
        'workspace', w.name,
        'name', civ.name,
        'version_number', civ.version_number,
        'approved_at', civ.approved_at
      )), '[]'::json)
      from custom_instrument_versions civ
      join custom_instruments ci on ci.id = civ.custom_instrument_id
      join workspaces w on w.id = ci.workspace_id
      where civ.approved_by = auth.uid()
    ),
    'learning_progress', (
      select coalesce(json_agg(json_build_object(
        'ref_type', lp.ref_type,
        'ref_id', lp.ref_id,
        'learned_at', lp.learned_at,
        'box', lp.box,
        'next_review_at', lp.next_review_at
      )), '[]'::json)
      from learning_progress lp
      where lp.user_id = auth.uid()
    ),
    'contributor_application', (
      select json_build_object(
        'full_name', ca.full_name,
        'email', ca.email,
        'country', ca.country,
        'organization_name', ca.organization_name,
        'professional_role', ca.professional_role,
        'years_experience', ca.years_experience,
        'linkedin_url', ca.linkedin_url,
        'certifications', ca.certifications,
        'publications_or_teaching', ca.publications_or_teaching,
        'motivation_letter', ca.motivation_letter,
        'status', ca.status,
        'created_at', ca.created_at
      )
      from contributor_applications ca
      where ca.user_id = auth.uid()
      order by ca.created_at desc
      limit 1
    ),
    'contributor_profile', (
      select json_build_object(
        'level', cp.level,
        'public_display_name', cp.public_display_name,
        'public_bio', cp.public_bio,
        'show_organization', cp.show_organization,
        'is_public', cp.is_public,
        'status', cp.status,
        'approved_at', cp.approved_at
      )
      from contributor_profiles cp
      where cp.user_id = auth.uid()
    ),
    -- A partir de aqui, lo anadido en la auditoria de madurez 2026-10-29.
    'favorites', (
      select coalesce(json_agg(json_build_object(
        'ref_type', f.ref_type,
        'ref_id', f.ref_id,
        'created_at', f.created_at
      )), '[]'::json)
      from favorites f
      where f.user_id = auth.uid()
    ),
    'recent_views', (
      select coalesce(json_agg(json_build_object(
        'ref_type', rv.ref_type,
        'ref_id', rv.ref_id,
        'viewed_at', rv.viewed_at
      )), '[]'::json)
      from recent_views rv
      where rv.user_id = auth.uid()
    ),
    -- Sin el fcm_token en si (es un identificador tecnico de dispositivo,
    -- no un dato de portabilidad util) -- solo la plataforma y las fechas.
    'device_tokens', (
      select coalesce(json_agg(json_build_object(
        'platform', dt.platform,
        'created_at', dt.created_at,
        'updated_at', dt.updated_at
      )), '[]'::json)
      from device_tokens dt
      where dt.user_id = auth.uid()
    ),
    'content_follows', (
      select coalesce(json_agg(json_build_object(
        'ref_type', cf.ref_type,
        'ref_id', cf.ref_id,
        'created_at', cf.created_at
      )), '[]'::json)
      from content_follows cf
      where cf.user_id = auth.uid()
    ),
    'instrument_incidents_reported', (
      select coalesce(json_agg(json_build_object(
        'instrument_ref_type', ii.instrument_ref_type,
        'instrument_ref_id', ii.instrument_ref_id,
        'severity', ii.severity,
        'status', ii.status,
        'description', ii.description,
        'created_at', ii.created_at
      )), '[]'::json)
      from instrument_incidents ii
      where ii.reported_by = auth.uid()
    ),
    'instrument_incidents_resolved', (
      select coalesce(json_agg(json_build_object(
        'instrument_ref_type', ii.instrument_ref_type,
        'instrument_ref_id', ii.instrument_ref_id,
        'root_cause', ii.root_cause,
        'corrective_action', ii.corrective_action,
        'resolved_at', ii.resolved_at
      )), '[]'::json)
      from instrument_incidents ii
      where ii.resolved_by = auth.uid()
    ),
    'instrument_incidents_verified', (
      select coalesce(json_agg(json_build_object(
        'instrument_ref_type', ii.instrument_ref_type,
        'instrument_ref_id', ii.instrument_ref_id,
        'verification_notes', ii.verification_notes,
        'verified_at', ii.verified_at
      )), '[]'::json)
      from instrument_incidents ii
      where ii.verified_by = auth.uid()
    ),
    'team_quizzes_created', (
      select coalesce(json_agg(json_build_object(
        'team', t.name,
        'title', tq.title,
        'instrument_count', jsonb_array_length(tq.instrument_ids),
        'created_at', tq.created_at
      )), '[]'::json)
      from team_quizzes tq
      join teams t on t.id = tq.team_id
      where tq.created_by = auth.uid()
    ),
    'app_feedback_submitted', (
      select coalesce(json_agg(json_build_object(
        'category', af.category,
        'message', af.message,
        'created_at', af.created_at
      )), '[]'::json)
      from app_feedback af
      where af.user_id = auth.uid()
    ),
    'editorial_comments_authored', (
      select coalesce(json_agg(json_build_object(
        'ref_type', ec.ref_type,
        'ref_id', ec.ref_id,
        'body', ec.body,
        'resolved', ec.resolved,
        'created_at', ec.created_at
      )), '[]'::json)
      from editorial_comments ec
      where ec.author_id = auth.uid()
    ),
    -- schema_v78
    'reading_confirmations', (
      select coalesce(json_agg(json_build_object(
        'ref_type', rc.ref_type,
        'ref_id', rc.ref_id,
        'version_number', rc.version_number,
        'confirmed_at', rc.confirmed_at
      )), '[]'::json)
      from reading_confirmations rc
      where rc.user_id = auth.uid()
    ),
    'reading_assignments', (
      select coalesce(json_agg(json_build_object(
        'ref_type', ra.ref_type,
        'ref_id', ra.ref_id,
        'due_date', ra.due_date,
        'created_at', ra.created_at
      )), '[]'::json)
      from reading_assignments ra
      where ra.user_id = auth.uid()
    ),
    'onboarding_plans_assigned', (
      select coalesce(json_agg(json_build_object(
        'plan', op.name,
        'due_date', oa.due_date,
        'assigned_at', oa.assigned_at
      )), '[]'::json)
      from onboarding_plan_assignments oa
      join onboarding_plans op on op.id = oa.plan_id
      where oa.user_id = auth.uid()
    ),
    'content_reports_submitted', (
      select coalesce(json_agg(json_build_object(
        'ref_type', cr.instrument_ref_type,
        'ref_id', cr.instrument_ref_id,
        'description', cr.description,
        'status', cr.status,
        'created_at', cr.created_at
      )), '[]'::json)
      from catalog_content_reports cr
      where cr.reported_by = auth.uid()
    )
  ) into v_result;

  return v_result;
end;
$$;

-- ============================================================ Comprovació
-- Tot ha de donar `true`.
select
  not has_function_privilege('anon', 'log_audit_event(uuid, text, text, uuid, uuid, jsonb)', 'execute')
    and not has_function_privilege('authenticated', 'log_audit_event(uuid, text, text, uuid, uuid, jsonb)', 'execute') as auditoria_tancada,
  (select count(*) = 18 from pg_trigger where tgname in ('guard_version_columns', 'guard_published_version')) as aprovacio_protegida,
  not exists (select 1 from pg_class c where c.relnamespace = 'public'::regnamespace and c.relkind = 'r' and c.relrowsecurity
              and not exists (select 1 from pg_policies p where p.schemaname = 'public' and p.tablename = c.relname and p.policyname = 'mfa_required')) as mfa_a_totes_les_taules,
  (select count(*) >= 4 from pg_proc where prosrc like '%#variable_conflict%' and pronamespace = 'public'::regnamespace) as altes_arreglades,
  (select count(*) from contributor_profiles where level in ('reviewer', 'editorial_board') and status = 'active') > 0 as hi_ha_revisors_de_fotos;
