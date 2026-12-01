-- schema_v76: suspendre col·laboradors i denunciar usuaris (política de
-- contingut generat per usuaris de Google Play).
--
-- * contributor_profiles.status = 'suspended' ja impedia crear o enviar res
--   nou (my_is_active_contributor, v29/v48). Ara, a més, el que ja havia
--   publicat deixa de ser visible per a tothom menys per a la pròpia persona i
--   per a revisors/Consell Editorial. Tornar-lo a 'active' ho torna a mostrar
--   tal com estava (no s'arxiva res).
-- * set_contributor_status(): el Consell Editorial ho fa des de l'app.
-- * catalog_content_reports admet 'user' (instrument_ref_id = user_id).

create or replace function is_suspended_contributor(p_user_id uuid)
returns boolean
language sql
security definer
stable
set search_path = public
as $$
  select exists (select 1 from contributor_profiles where user_id = p_user_id and status = 'suspended')
$$;
revoke all on function is_suspended_contributor(uuid) from public;
grant execute on function is_suspended_contributor(uuid) to anon, authenticated;

-- Per a les fitxes: security definer perquè la RLS de les versions (que ja
-- amaga la versió d'algú suspès) no faci que no es trobi i es mostri la fitxa.
create or replace function is_suspended_version_author(p_version_id uuid)
returns boolean
language sql
security definer
stable
set search_path = public
as $$
  select exists (
    select 1 from (
      select author_id from public_document_versions where id = p_version_id
      union all select author_id from public_tray_versions where id = p_version_id
      union all select author_id from public_instrument_versions where id = p_version_id
    ) v
    where is_suspended_contributor(v.author_id))
$$;
revoke all on function is_suspended_version_author(uuid) from public;
grant execute on function is_suspended_version_author(uuid) to anon, authenticated;

-- Versions: una versió publicada d'algú suspès ja no es veu.
drop policy if exists "public_document_versions_select" on public_document_versions;
create policy "public_document_versions_select" on public_document_versions
  for select using (
    (status = 'published' and not is_suspended_contributor(author_id))
    or author_id = auth.uid() or my_is_reviewer_or_above());

drop policy if exists "public_tray_versions_select" on public_tray_versions;
create policy "public_tray_versions_select" on public_tray_versions
  for select using (
    (status = 'published' and not is_suspended_contributor(author_id))
    or author_id = auth.uid() or my_is_reviewer_or_above());

drop policy if exists "public_instrument_versions_select" on public_instrument_versions;
create policy "public_instrument_versions_select" on public_instrument_versions
  for select using (
    (status = 'published' and not is_suspended_contributor(author_id))
    or author_id = auth.uid() or my_is_reviewer_or_above());

-- Fitxes: la llista no ha de mostrar entrades buides d'algú suspès.
drop policy if exists "public_documents_select" on public_documents;
create policy "public_documents_select" on public_documents
  for select using (
    published_version_id is null or created_by = auth.uid() or my_is_reviewer_or_above()
    or not is_suspended_version_author(published_version_id));

drop policy if exists "public_trays_select" on public_trays;
create policy "public_trays_select" on public_trays
  for select using (
    published_version_id is null or created_by = auth.uid() or my_is_reviewer_or_above()
    or not is_suspended_version_author(published_version_id));

drop policy if exists "public_instruments_select" on public_instruments;
create policy "public_instruments_select" on public_instruments
  for select using (
    published_version_id is null or created_by = auth.uid() or my_is_reviewer_or_above()
    or not is_suspended_version_author(published_version_id));

-- Suspendre / reactivar (només Consell Editorial actiu; mai un mateix).
create or replace function set_contributor_status(p_user_id uuid, p_status text)
returns void
language plpgsql
security definer
set search_path = public
as $$
begin
  if not my_is_editorial_board() then
    raise exception 'Només el Consell Editorial pot canviar l''estat d''un col·laborador';
  end if;
  if p_status not in ('active', 'suspended') then
    raise exception 'Estat no vàlid: %', p_status;
  end if;
  if p_user_id = auth.uid() then
    raise exception 'No et pots canviar el teu propi estat';
  end if;
  update contributor_profiles set status = p_status where user_id = p_user_id;
  if not found then
    raise exception 'Aquesta persona no és col·laboradora';
  end if;
end;
$$;
revoke all on function set_contributor_status(uuid, text) from public, anon;
grant execute on function set_contributor_status(uuid, text) to authenticated;

alter table catalog_content_reports
  drop constraint if exists catalog_content_reports_instrument_ref_type_check;
alter table catalog_content_reports
  add constraint catalog_content_reports_instrument_ref_type_check
  check (instrument_ref_type in ('catalog', 'custom', 'position', 'guide', 'public', 'user'));
