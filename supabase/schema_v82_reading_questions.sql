-- schema_v82: preguntes de comprensió per a «llegit i entès».
--
-- Les escriu qui aprova a l'espai; són opcionals. Si un contingut en té, només
-- es registra la lectura quan totes les respostes són correctes. Els intents
-- fallits no es desen enlloc.
--
-- Idempotent. Sense preguntes, tot funciona com fins ara, també a les apps ja
-- instal·lades.

create table if not exists reading_questions (
  organization_id uuid not null references organizations(id) on delete cascade,
  ref_type text not null check (ref_type in ('group_document', 'tray', 'preference_card')),
  ref_id uuid not null,
  -- [{"question": text, "options": [text, ...], "correct": int des de 0}]
  questions jsonb not null,
  updated_at timestamptz not null default now(),
  primary key (ref_type, ref_id)
);
-- Sense cap política de lectura, a propòsit: conté les respostes. Tot passa
-- pels RPC d'aquest fitxer.
alter table reading_questions enable row level security;
revoke all on reading_questions from anon, authenticated;
drop policy if exists mfa_required on reading_questions;
create policy mfa_required on reading_questions as restrictive for all to authenticated
  using ((select public.mfa_satisfied())) with check ((select public.mfa_satisfied()));

-- Quantes preguntes va encertar en confirmar. NULL: no n'hi havia.
alter table reading_confirmations add column if not exists quiz_total int;

-- ------------------------------------------------------------- Qui aprova

create or replace function set_reading_questions(p_ref_type text, p_ref_id uuid, p_questions jsonb)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  r record;
  q jsonb;
  o jsonb;
  v_clean jsonb := '[]'::jsonb;
  v_options jsonb;
begin
  select * into r from reading_ref(p_ref_type, p_ref_id);
  if r.organization_id is null or r.organization_id is distinct from my_hospital_id()
     or coalesce(my_workspace_role(r.workspace_id), '') not in ('approver', 'administrator') then
    raise exception 'Només qui aprova en aquest espai pot canviar les preguntes';
  end if;
  if coalesce(jsonb_typeof(p_questions), '') <> 'array' or jsonb_array_length(p_questions) > 5 then
    raise exception 'Hi pot haver fins a 5 preguntes';
  end if;
  for q in select * from jsonb_array_elements(p_questions) loop
    if coalesce(jsonb_typeof(q->'question'), '') <> 'string' or length(trim(q->>'question')) not between 1 and 300 then
      raise exception 'Cada pregunta ha de tenir text (màxim 300 caràcters)';
    end if;
    if coalesce(jsonb_typeof(q->'options'), '') <> 'array' or jsonb_array_length(q->'options') not between 2 and 4 then
      raise exception 'Cada pregunta ha de tenir entre 2 i 4 respostes';
    end if;
    v_options := '[]'::jsonb;
    for o in select * from jsonb_array_elements(q->'options') loop
      if jsonb_typeof(o) <> 'string' or length(trim(o #>> '{}')) not between 1 and 200 then
        raise exception 'Cada resposta ha de tenir text (màxim 200 caràcters)';
      end if;
      v_options := v_options || to_jsonb(trim(o #>> '{}'));
    end loop;
    if coalesce(q->>'correct', '') !~ '^[0-3]$' or (q->>'correct')::int >= jsonb_array_length(v_options) then
      raise exception 'Cal marcar la resposta correcta';
    end if;
    v_clean := v_clean || jsonb_build_object(
      'question', trim(q->>'question'), 'options', v_options, 'correct', (q->>'correct')::int);
  end loop;

  if jsonb_array_length(v_clean) = 0 then
    delete from reading_questions where ref_type = p_ref_type and ref_id = p_ref_id;
    if not found then return; end if;
  else
    insert into reading_questions (organization_id, ref_type, ref_id, questions)
    values (r.organization_id, p_ref_type, p_ref_id, v_clean)
    on conflict (ref_type, ref_id) do update set questions = excluded.questions, updated_at = now();
  end if;
  -- El text de les preguntes no va a l'auditoria: la pot llegir més gent.
  perform log_audit_event(
    r.organization_id, 'reading_questions_changed', 'reading', p_ref_id, r.workspace_id,
    jsonb_build_object('ref_type', p_ref_type, 'title', r.title, 'count', jsonb_array_length(v_clean)));
end;
$$;

-- Amb les respostes, per editar-les.
create or replace function reading_questions_for_edit(p_ref_type text, p_ref_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  r record;
begin
  select * into r from reading_ref(p_ref_type, p_ref_id);
  if r.organization_id is null or r.organization_id is distinct from my_hospital_id()
     or coalesce(my_workspace_role(r.workspace_id), '') not in ('approver', 'administrator') then
    raise exception 'No autoritzat';
  end if;
  return coalesce((select q.questions from reading_questions q
                   where q.ref_type = p_ref_type and q.ref_id = p_ref_id), '[]'::jsonb);
end;
$$;

-- --------------------------------------------------------------- Qui llegeix

-- Sense dir quina és la correcta.
create or replace function reading_quiz(p_ref_type text, p_ref_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  r record;
begin
  select * into r from reading_ref(p_ref_type, p_ref_id);
  if r.organization_id is null or r.organization_id is distinct from my_hospital_id()
     or my_workspace_role(r.workspace_id) is null then
    raise exception 'No autoritzat';
  end if;
  return coalesce((select jsonb_agg(e.q - 'correct' order by e.n)
                   from reading_questions rq, jsonb_array_elements(rq.questions) with ordinality e(q, n)
                   where rq.ref_type = p_ref_type and rq.ref_id = p_ref_id), '[]'::jsonb);
end;
$$;

-- Com a v78, més les respostes. Codis per a l'app:
--   IQ001: falten respostes (o les preguntes han canviat)
--   IQ002: n'hi ha d'incorrectes; `detail` diu quines, des d'1.
drop function if exists confirm_reading(text, uuid, int);
create or replace function confirm_reading(
  p_ref_type text, p_ref_id uuid, p_expected_version int default null, p_answers int[] default null)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  r record;
  v_questions jsonb;
  v_total int;
  v_wrong text;
begin
  select * into r from reading_ref(p_ref_type, p_ref_id);
  if r.organization_id is null or r.organization_id is distinct from my_hospital_id()
     or my_workspace_role(r.workspace_id) is null then
    raise exception 'No autoritzat';
  end if;
  if r.published_version_id is null then
    raise exception 'Encara no té cap versió publicada';
  end if;
  if p_expected_version is not null and p_expected_version <> r.version_number then
    raise exception 'S''ha publicat una versió nova. Torna a obrir el document i llegeix-la abans de confirmar.';
  end if;

  select questions, jsonb_array_length(questions) into v_questions, v_total
  from reading_questions where ref_type = p_ref_type and ref_id = p_ref_id;
  if v_total is not null then
    if coalesce(cardinality(p_answers), 0) <> v_total then
      raise exception 'Aquest contingut té preguntes de comprensió. Actualitza Instriq per respondre-les i confirmar la lectura.'
        using errcode = 'IQ001';
    end if;
    select string_agg(e.n::text, ',' order by e.n) into v_wrong
    from jsonb_array_elements(v_questions) with ordinality e(q, n)
    where (e.q->>'correct')::int is distinct from (p_answers[array_lower(p_answers, 1) + e.n::int - 1]);
    if v_wrong is not null then
      raise exception 'Hi ha respostes incorrectes' using errcode = 'IQ002', detail = v_wrong;
    end if;
  end if;

  insert into reading_confirmations (organization_id, ref_type, ref_id, version_id, version_number, user_id, quiz_total)
  values (r.organization_id, p_ref_type, p_ref_id, r.published_version_id, r.version_number, auth.uid(), v_total)
  on conflict do nothing;
  if not found then return; end if; -- ja confirmada: no es torna a apuntar
  perform log_audit_event(
    r.organization_id, 'reading_confirmed', 'reading', p_ref_id, r.workspace_id,
    jsonb_build_object('ref_type', p_ref_type, 'title', r.title, 'version_number', r.version_number)
      || case when v_total is null then '{}'::jsonb else jsonb_build_object('quiz_total', v_total) end);
end;
$$;

-- Com a v77, amb la columna quiz_total al final.
drop function if exists reading_status(text, uuid);
create or replace function reading_status(p_ref_type text, p_ref_id uuid)
returns table (user_id uuid, display_name text, via text, due_date date,
               confirmed_version int, confirmed_at timestamptz, state text, quiz_total int)
language plpgsql
stable
security definer
set search_path = public
as $$
declare
  r record;
begin
  select * into r from reading_ref(p_ref_type, p_ref_id);
  if r.organization_id is null or r.organization_id is distinct from my_hospital_id()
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
           _reading_state(c.version_number, r.min_version), c.quiz_total
    from people p
    left join profiles pr on pr.id = p.user_id
    left join lateral (select rc.version_number, rc.confirmed_at, rc.quiz_total from reading_confirmations rc
                       where rc.user_id = p.user_id and rc.ref_type = p_ref_type and rc.ref_id = p_ref_id
                       order by rc.version_number desc limit 1) c on true
    order by 7 desc, pr.display_name;
end;
$$;

-- Exportació de dades personals: s'hi afegeix quiz_total.
do $$
declare d text := pg_get_functiondef('public.export_my_account_data()'::regprocedure);
begin
  if position('rc.quiz_total' in d) = 0 then
    execute replace(d, '''confirmed_at'', rc.confirmed_at', '''quiz_total'', rc.quiz_total, ''confirmed_at'', rc.confirmed_at');
  end if;
end $$;

-- ============================================================== Permisos

revoke all on function set_reading_questions(text, uuid, jsonb) from public, anon;
revoke all on function reading_questions_for_edit(text, uuid) from public, anon;
revoke all on function reading_quiz(text, uuid) from public, anon;
revoke all on function confirm_reading(text, uuid, int, int[]) from public, anon;
revoke all on function reading_status(text, uuid) from public, anon;
grant execute on function set_reading_questions(text, uuid, jsonb) to authenticated;
grant execute on function reading_questions_for_edit(text, uuid) to authenticated;
grant execute on function reading_quiz(text, uuid) to authenticated;
grant execute on function confirm_reading(text, uuid, int, int[]) to authenticated;
grant execute on function reading_status(text, uuid) to authenticated;

-- PostgREST ha de veure les signatures noves de seguida.
notify pgrst, 'reload schema';

-- Tot ha de donar `true`.
select
  (select count(*) = 1 from pg_proc where proname = 'confirm_reading' and pronamespace = 'public'::regnamespace) as confirmacio,
  not has_table_privilege('authenticated', 'reading_questions', 'select')
    and not has_table_privilege('anon', 'reading_questions', 'select') as respostes_protegides,
  position('rc.quiz_total' in pg_get_functiondef('public.export_my_account_data()'::regprocedure)) > 0 as exportacio,
  not has_function_privilege('anon', 'reading_quiz(text, uuid)', 'execute')
    and not has_function_privilege('anon', 'set_reading_questions(text, uuid, jsonb)', 'execute')
    and not has_function_privilege('anon', 'reading_questions_for_edit(text, uuid)', 'execute')
    and not has_function_privilege('anon', 'confirm_reading(text, uuid, int, int[])', 'execute')
    and not has_function_privilege('anon', 'reading_status(text, uuid)', 'execute') as sense_acces_anonim;
