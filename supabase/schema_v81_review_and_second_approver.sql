-- schema_v81: data de revisió dels protocols i tècniques, i segona persona
-- que aprova (opcional, per centre).
--
-- Idempotent. Les apps ja instal·lades funcionen igual: cap centre té
-- l'opció activada i cap document té data fins que algú els la posa.

-- ==================================================== 1. Data de revisió

alter table group_documents add column if not exists review_interval_months int
  check (review_interval_months between 1 and 60);
alter table group_documents add column if not exists next_review_on date;
create index if not exists group_documents_next_review_idx
  on group_documents (organization_id, next_review_on) where next_review_on is not null;

-- Des de l'app no s'escriuen directament. En publicar una versió nova, el
-- termini torna a començar.
create or replace function group_documents_review_date()
returns trigger
language plpgsql
set search_path = public
as $$
begin
  if current_user in ('anon', 'authenticated')
     and (new.review_interval_months, new.next_review_on) is distinct from
         (case when tg_op = 'UPDATE' then old.review_interval_months end,
          case when tg_op = 'UPDATE' then old.next_review_on end) then
    raise exception 'La data de revisió es canvia amb set_document_review().';
  end if;
  if tg_op = 'UPDATE' and new.published_version_id is distinct from old.published_version_id
     and new.review_interval_months is not null then
    new.next_review_on := (current_date + make_interval(months => new.review_interval_months))::date;
  end if;
  return new;
end;
$$;
drop trigger if exists group_documents_review_date on group_documents;
create trigger group_documents_review_date before insert or update on group_documents
for each row execute function group_documents_review_date();

-- Amb el mateix termini que ja tenia: «revisat, continua vigent».
-- Amb un altre: canvia el termini. Amb NULL: el treu.
create or replace function set_document_review(p_document_id uuid, p_months int)
returns date
language plpgsql
security definer
set search_path = public
as $$
declare
  d group_documents;
  v_next date;
begin
  select * into d from group_documents where id = p_document_id for update;
  if coalesce(my_workspace_role(d.workspace_id), '') not in ('approver', 'administrator') then
    raise exception 'Només qui aprova en aquest espai pot canviar la revisió';
  end if;
  if d.published_version_id is null then
    raise exception 'Encara no té cap versió publicada';
  end if;
  if p_months not between 1 and 60 then
    raise exception 'El termini ha de ser d''entre 1 i 60 mesos';
  end if;
  v_next := (current_date + make_interval(months => p_months))::date;
  update group_documents set review_interval_months = p_months, next_review_on = v_next where id = p_document_id;
  perform log_audit_event(
    d.organization_id,
    case when p_months = d.review_interval_months then 'document_reviewed' else 'document_review_scheduled' end,
    'group_document', p_document_id, d.workspace_id,
    jsonb_build_object('title', (select title from group_document_versions where id = d.published_version_id),
                       'kind', d.kind, 'version_id', d.published_version_id, 'months', p_months, 'next_review_on', v_next));
  return v_next;
end;
$$;

-- Els que toca revisar d'aquí a 30 dies o ja han caducat, dels espais on
-- aprova qui ho demana.
create or replace function my_documents_to_review()
returns table (document_id uuid, title text, next_review_on date)
language sql
stable
security definer
set search_path = public
as $$
  select d.id, v.title, d.next_review_on
  from group_documents d
  join group_document_versions v on v.id = d.published_version_id
  where d.organization_id = my_hospital_id()
    and d.next_review_on <= current_date + 30
    and my_workspace_role(d.workspace_id) in ('approver', 'administrator')
  order by d.next_review_on, v.title
$$;

-- ============================================ 2. Segona persona que aprova

alter table organizations add column if not exists require_second_approver boolean not null default false;

-- Com a v78, més la columna nova: només amb l'RPC, que ho deixa a l'auditoria.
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
  if new.require_second_approver is distinct from old.require_second_approver
     and current_user in ('anon', 'authenticated') then
    raise exception 'Aquesta opció es canvia amb set_require_second_approver().';
  end if;
  return new;
end;
$$;

create or replace function set_require_second_approver(p_enabled boolean)
returns void
language plpgsql
security definer
set search_path = public
as $$
begin
  if my_is_hospital_admin() is not true then
    raise exception 'Només l''administració del centre pot canviar aquesta opció';
  end if;
  update organizations set require_second_approver = p_enabled
  where id = my_hospital_id() and require_second_approver is distinct from p_enabled;
  if found then
    perform log_audit_event(my_hospital_id(), 'second_approver_changed', 'organization', my_hospital_id(), null,
                            jsonb_build_object('enabled', p_enabled));
  end if;
end;
$$;

-- Un sol lloc per a tots els tipus de contingut: el moment en què una versió
-- passa a publicada. Arguments: taula de la capçalera i columna que hi apunta.
create or replace function enforce_second_approver()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  v_required boolean;
begin
  if new.status = 'published' and new.author_id = auth.uid()
     and (tg_op = 'INSERT' or old.status is distinct from 'published') then
    execute format('select o.require_second_approver from %I h join organizations o on o.id = h.organization_id where h.id = $1', tg_argv[0])
      into v_required using (to_jsonb(new) ->> tg_argv[1])::uuid;
    if v_required then
      raise exception 'En aquest centre, qui escriu una versió no la pot aprovar: cal una altra persona.'
        using hint = 'second_approver';
    end if;
  end if;
  return new;
end;
$$;

do $$
declare t text[];
begin
  foreach t slice 1 in array array[
    ['group_document_versions', 'group_documents', 'document_id'],
    ['tray_versions', 'trays', 'tray_id'],
    ['preference_card_versions', 'preference_cards', 'card_id'],
    ['custom_instrument_versions', 'custom_instruments', 'custom_instrument_id'],
    ['instrument_sterilization_method_versions', 'instrument_sterilization_methods', 'method_id'],
    ['instrument_technical_info_versions', 'instrument_technical_info', 'info_id']] loop
    execute format('drop trigger if exists enforce_second_approver on %I', t[1]);
    execute format('create trigger enforce_second_approver before insert or update on %I for each row execute function enforce_second_approver(%L, %L)', t[1], t[2], t[3]);
  end loop;
end $$;

-- ============================================================== Permisos

revoke all on function group_documents_review_date() from public, anon, authenticated;
revoke all on function enforce_second_approver() from public, anon, authenticated;
revoke all on function set_document_review(uuid, int) from public, anon;
revoke all on function my_documents_to_review() from public, anon;
revoke all on function set_require_second_approver(boolean) from public, anon;
grant execute on function set_document_review(uuid, int) to authenticated;
grant execute on function my_documents_to_review() to authenticated;
grant execute on function set_require_second_approver(boolean) to authenticated;

-- Tot ha de donar `true`.
select
  (select count(*) = 2 from information_schema.columns where table_schema = 'public' and table_name = 'group_documents'
     and column_name in ('review_interval_months', 'next_review_on')) as data_de_revisio,
  (select count(*) = 6 from pg_trigger where tgname = 'enforce_second_approver') as segona_persona,
  not exists (select 1 from organizations where require_second_approver) as desactivada_per_defecte,
  not has_function_privilege('anon', 'set_document_review(uuid, int)', 'execute')
    and not has_function_privilege('anon', 'my_documents_to_review()', 'execute')
    and not has_function_privilege('anon', 'set_require_second_approver(boolean)', 'execute') as sense_acces_anonim;
