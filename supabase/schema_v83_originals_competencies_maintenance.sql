-- schema_v83: PDF original dels protocols, competències validades i avisos de
-- manteniment. I una correcció: editar o restaurar perdia camps.
--
-- Idempotent. Les apps ja instal·lades funcionen igual.

-- ============================================ 1. PDF original del document

alter table group_document_versions add column if not exists attachment_path text;
alter table group_document_versions add column if not exists attachment_name text
  check (length(attachment_name) between 1 and 200);
create index if not exists group_document_versions_attachment_idx
  on group_document_versions (attachment_path) where attachment_path is not null;

insert into storage.buckets (id, name, public) values ('document-files', 'document-files', false)
on conflict do nothing;
update storage.buckets set public = false, file_size_limit = 15728640, allowed_mime_types = array['application/pdf']
where id = 'document-files';

-- Ruta: {organization_id}/{workspace_id}/{document_id}/{uuid}.pdf
create or replace function can_write_document_file(p_name text)
returns boolean
language plpgsql
stable
security definer
set search_path = public
as $$
begin
  if p_name !~ '^[0-9a-f-]{36}/[0-9a-f-]{36}/[0-9a-f-]{36}/[0-9a-f-]{36}\.pdf$' then
    return false;
  end if;
  return exists (
    select 1 from group_documents d
    where d.id::text = split_part(p_name, '/', 3)
      and d.workspace_id::text = split_part(p_name, '/', 2)
      and d.organization_id::text = split_part(p_name, '/', 1)
      and my_workspace_role(d.workspace_id) in ('editor', 'approver', 'administrator'));
end;
$$;
revoke all on function can_write_document_file(text) from public, anon;
grant execute on function can_write_document_file(text) to authenticated;

drop policy if exists document_files_insert on storage.objects;
create policy document_files_insert on storage.objects for insert to authenticated
  with check (bucket_id = 'document-files' and can_write_document_file(name));
-- Veu el fitxer qui pot veure alguna versió que el fa servir: la subconsulta
-- passa per les polítiques de group_document_versions.
drop policy if exists document_files_select on storage.objects;
create policy document_files_select on storage.objects for select to authenticated
  using (bucket_id = 'document-files' and (
    can_write_document_file(name)
    or exists (select 1 from group_document_versions v where v.attachment_path = storage.objects.name)));
-- Sense update ni delete, a propòsit: el PDF d'una versió aprovada és evidència.
-- ponytail: els PDF de borradors descartats es queden a Storage; si l'espai
-- s'omple, esborrar els que cap versió fa servir.

-- ========================= 2. Una versió nova parteix de TOT el que hi havia

-- L'app copiava el contingut camp per camp i se'n deixava: en editar un
-- document publicat es perdien consumibles, posició, anestèsia i sutures, i en
-- restaurar una versió, també l'especialitat. Es completa aquí, que val també
-- per a les apps ja instal·lades. Només en crear l'esborrany: després, qui
-- edita pot buidar el que vulgui.
create or replace function inherit_from_base_version()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  b jsonb;
  n jsonb := to_jsonb(new);
  f text;
begin
  if new.based_on_version_id is null then return new; end if;
  -- Només d'una versió del mateix contingut: si no, serviria per copiar-se el
  -- d'un altre centre.
  execute format('select to_jsonb(v) from %I v where v.id = $1 and v.%I = $2', tg_table_name, tg_argv[0])
    into b using new.based_on_version_id, (n->>tg_argv[0])::uuid;
  if b is null then return new; end if;
  foreach f in array tg_argv[1:] loop
    if coalesce(n->f, 'null'::jsonb) in ('null'::jsonb, '[]'::jsonb) then
      n := n || jsonb_build_object(f, b->f);
    end if;
  end loop;
  return jsonb_populate_record(new, n);
end;
$$;
revoke all on function inherit_from_base_version() from public, anon, authenticated;
drop trigger if exists a_inherit_from_base on group_document_versions;
create trigger a_inherit_from_base before insert on group_document_versions for each row
execute function inherit_from_base_version('document_id', 'specialty_id', 'consumables', 'patient_positioning',
  'anesthesia_notes', 'related_suture_ids', 'attachment_path', 'attachment_name');
drop trigger if exists a_inherit_from_base on tray_versions;
create trigger a_inherit_from_base before insert on tray_versions for each row
execute function inherit_from_base_version('tray_id', 'specialty_id');

-- El PDF ha de ser d'aquest espai: si no, apuntant a la ruta d'un altre centre
-- s'hi tindria accés.
create or replace function check_document_attachment()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  if new.attachment_path is null then
    new.attachment_name := null;
  elsif tg_op = 'INSERT' or new.attachment_path is distinct from old.attachment_path then
    if not exists (select 1 from group_documents d where d.id = new.document_id
                   and new.attachment_path ~ ('^' || d.organization_id || '/' || d.workspace_id || '/' || d.id || '/[0-9a-f-]{36}\.pdf$')) then
      raise exception 'Aquest fitxer no és d''aquest document';
    end if;
  end if;
  return new;
end;
$$;
revoke all on function check_document_attachment() from public, anon, authenticated;
drop trigger if exists check_document_attachment on group_document_versions;
create trigger check_document_attachment before insert or update on group_document_versions
for each row execute function check_document_attachment();

-- ================================================ 3. Competències validades

create table if not exists competencies (
  id uuid primary key default gen_random_uuid(),
  organization_id uuid not null references organizations(id) on delete cascade,
  workspace_id uuid not null references workspaces(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  ref_type text not null check (ref_type in ('group_document', 'tray', 'preference_card')),
  ref_id uuid not null,
  title text not null,
  version_number int not null,
  validated_by uuid references auth.users(id) on delete set null,
  validated_at timestamptz not null default now(),
  valid_until date,
  unique (user_id, ref_type, ref_id)
);
create index if not exists competencies_org_idx on competencies (organization_id);
alter table competencies enable row level security;
revoke all on competencies from anon;
revoke insert, update, delete on competencies from authenticated;
-- Cadascú veu les seves; qui aprova, les del seu espai.
drop policy if exists competencies_select on competencies;
create policy competencies_select on competencies for select to authenticated
  using (user_id = auth.uid()
    or (organization_id = my_hospital_id() and my_workspace_role(workspace_id) in ('approver', 'administrator')));
drop policy if exists mfa_required on competencies;
create policy mfa_required on competencies as restrictive for all to authenticated
  using ((select public.mfa_satisfied())) with check ((select public.mfa_satisfied()));

-- «Ho sap fer», signat per qui aprova a l'espai. Tornar-ho a validar renova la
-- data i la versió; cada signatura queda a l'auditoria.
create or replace function validate_competency(p_user_id uuid, p_ref_type text, p_ref_id uuid, p_valid_until date default null)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  r record;
begin
  select * into r from reading_ref(p_ref_type, p_ref_id);
  if r.organization_id is null or r.organization_id is distinct from my_hospital_id()
     or coalesce(my_workspace_role(r.workspace_id), '') not in ('approver', 'administrator') then
    raise exception 'Només qui aprova en aquest espai pot validar competències';
  end if;
  if r.published_version_id is null then
    raise exception 'Encara no té cap versió publicada';
  end if;
  if p_user_id = auth.uid() then
    raise exception 'La teva competència l''ha de validar una altra persona';
  end if;
  if not exists (select 1 from profiles where id = p_user_id and organization_id = r.organization_id) then
    raise exception 'Aquesta persona no és del centre';
  end if;
  if p_valid_until <= current_date then
    raise exception 'La data de caducitat ha de ser posterior a avui';
  end if;
  insert into competencies (organization_id, workspace_id, user_id, ref_type, ref_id, title, version_number, validated_by, valid_until)
  values (r.organization_id, r.workspace_id, p_user_id, p_ref_type, p_ref_id, coalesce(r.title, ''), r.version_number, auth.uid(), p_valid_until)
  on conflict (user_id, ref_type, ref_id) do update set
    organization_id = excluded.organization_id, workspace_id = excluded.workspace_id, title = excluded.title,
    version_number = excluded.version_number, validated_by = excluded.validated_by, validated_at = now(),
    valid_until = excluded.valid_until;
  perform log_audit_event(
    r.organization_id, 'competency_validated', 'competency', p_ref_id, r.workspace_id,
    jsonb_build_object('ref_type', p_ref_type, 'title', r.title, 'version_number', r.version_number,
                       'user_id', p_user_id, 'valid_until', p_valid_until));
end;
$$;

create or replace function revoke_competency(p_id uuid)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  c competencies;
begin
  select * into c from competencies where id = p_id;
  if c.id is null or c.organization_id is distinct from my_hospital_id()
     or coalesce(my_workspace_role(c.workspace_id), '') not in ('approver', 'administrator')
     or c.user_id = auth.uid() then
    raise exception 'Només qui aprova en aquest espai pot retirar competències';
  end if;
  delete from competencies where id = p_id;
  perform log_audit_event(
    c.organization_id, 'competency_revoked', 'competency', c.ref_id, c.workspace_id,
    jsonb_build_object('ref_type', c.ref_type, 'title', c.title, 'version_number', c.version_number, 'user_id', c.user_id));
end;
$$;

-- Les meves i les que puc supervisar, només de gent que encara és al centre.
-- state: ok | expired | outdated (hi ha hagut un canvi important des de llavors).
create or replace function list_competencies()
returns table (id uuid, user_id uuid, display_name text, ref_type text, ref_id uuid, title text, version_number int,
               validated_by_name text, validated_at timestamptz, valid_until date, state text, can_manage boolean)
language sql
stable
security definer
set search_path = public
as $$
  select c.id, c.user_id, p.display_name, c.ref_type, c.ref_id, coalesce(r.title, c.title), c.version_number,
         v.display_name, c.validated_at, c.valid_until,
         case when c.valid_until < current_date then 'expired'
              when c.version_number < r.min_version then 'outdated' else 'ok' end,
         c.user_id <> auth.uid() and coalesce(my_workspace_role(c.workspace_id) in ('approver', 'administrator'), false)
  from competencies c
  join profiles p on p.id = c.user_id and p.organization_id = c.organization_id
  left join profiles v on v.id = c.validated_by
  cross join lateral reading_ref(c.ref_type, c.ref_id) r
  where c.organization_id = my_hospital_id()
    and (c.user_id = auth.uid() or my_workspace_role(c.workspace_id) in ('approver', 'administrator'))
  order by p.display_name, 6
$$;

-- Exportació de dades personals.
do $$
declare d text := pg_get_functiondef('public.export_my_account_data()'::regprocedure);
begin
  if position('from competencies' in d) = 0 then
    execute replace(d, '''reading_confirmations'', (',
      '''competencies'', (
      select coalesce(json_agg(json_build_object(''title'', c.title, ''ref_type'', c.ref_type, ''ref_id'', c.ref_id,
        ''version_number'', c.version_number, ''validated_at'', c.validated_at, ''valid_until'', c.valid_until)), ''[]''::json)
      from competencies c
      where c.user_id = auth.uid()
    ),
    ''reading_confirmations'', (');
  end if;
end $$;

-- ================================================ 4. Avisos de manteniment

-- El que toca d'aquí a 30 dies o ja ha passat, per a qui pot editar a l'espai.
-- Sense data de l'últim manteniment es compta des que es va aprovar la fitxa.
create or replace function my_maintenance_due()
returns table (info_id uuid, instrument_ref_type text, instrument_ref_id text, custom_name text,
               workspace_id uuid, due_on date)
language sql
stable
security definer
set search_path = public
as $$
  select i.id, i.instrument_ref_type, i.instrument_ref_id, cv.name, i.workspace_id, x.due_on
  from instrument_technical_info i
  join instrument_technical_info_versions v on v.id = i.published_version_id
  cross join lateral (select coalesce(v.last_maintenance_at, v.approved_at::date, v.created_at::date)
                             + v.maintenance_interval_days as due_on) x
  left join custom_instruments ci on i.instrument_ref_type = 'custom' and ci.id::text = i.instrument_ref_id
  left join custom_instrument_versions cv on cv.id = ci.published_version_id
  where i.organization_id = my_hospital_id()
    and v.maintenance_interval_days between 1 and 36500
    and x.due_on <= current_date + 30
    and my_workspace_role(i.workspace_id) in ('editor', 'approver', 'administrator')
  order by x.due_on
$$;

-- Apuntar que s'ha fet no canvia el contingut clínic de la fitxa: no demana una
-- versió nova. Qui i quan queda a l'auditoria.
create or replace function record_maintenance(p_info_id uuid)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  i instrument_technical_info;
begin
  select * into i from instrument_technical_info where id = p_info_id;
  if i.id is null or i.organization_id is null or i.organization_id is distinct from my_hospital_id()
     or coalesce(my_workspace_role(i.workspace_id), '') not in ('editor', 'approver', 'administrator') then
    raise exception 'No autoritzat';
  end if;
  update instrument_technical_info_versions set last_maintenance_at = current_date
  where id = i.published_version_id and maintenance_interval_days is not null;
  if not found then raise exception 'Aquest instrument no té manteniment programat'; end if;
  perform log_audit_event(
    i.organization_id, 'maintenance_recorded', 'instrument_technical_info', i.id, i.workspace_id,
    jsonb_build_object('instrument_ref_type', i.instrument_ref_type, 'instrument_ref_id', i.instrument_ref_id));
end;
$$;

-- ============================================================== Permisos

revoke all on function validate_competency(uuid, text, uuid, date) from public, anon;
revoke all on function revoke_competency(uuid) from public, anon;
revoke all on function list_competencies() from public, anon;
revoke all on function my_maintenance_due() from public, anon;
revoke all on function record_maintenance(uuid) from public, anon;
grant execute on function validate_competency(uuid, text, uuid, date) to authenticated;
grant execute on function revoke_competency(uuid) to authenticated;
grant execute on function list_competencies() to authenticated;
grant execute on function my_maintenance_due() to authenticated;
grant execute on function record_maintenance(uuid) to authenticated;
notify pgrst, 'reload schema';

-- Les quatre primeres han de donar `true`. L'última és un nombre: documents
-- publicats que potser van perdre camps en editar-los (vegeu el punt 2).
select
  (select not public and file_size_limit = 15728640 from storage.buckets where id = 'document-files')
    and (select count(*) = 2 from pg_policies where policyname in ('document_files_insert', 'document_files_select')) as pdf_original,
  (select count(*) = 2 from pg_trigger where tgname = 'a_inherit_from_base') as edicio_corregida,
  position('from competencies' in pg_get_functiondef('public.export_my_account_data()'::regprocedure)) > 0
    and not has_table_privilege('authenticated', 'competencies', 'insert') as competencies,
  not has_function_privilege('anon', 'validate_competency(uuid, text, uuid, date)', 'execute')
    and not has_function_privilege('anon', 'revoke_competency(uuid)', 'execute')
    and not has_function_privilege('anon', 'list_competencies()', 'execute')
    and not has_function_privilege('anon', 'my_maintenance_due()', 'execute')
    and not has_function_privilege('anon', 'record_maintenance(uuid)', 'execute') as sense_acces_anonim,
  (select count(*) from group_documents d
     join group_document_versions v on v.id = d.published_version_id
     join group_document_versions b on b.id = v.based_on_version_id and b.document_id = d.id
   where (b.consumables <> '[]' and v.consumables = '[]')
      or (b.related_suture_ids <> '[]' and v.related_suture_ids = '[]')
      or (b.patient_positioning is not null and v.patient_positioning is null)
      or (b.anesthesia_notes is not null and v.anesthesia_notes is null)) as documents_a_repassar;
