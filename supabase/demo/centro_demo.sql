-- Centro de demostración: personas, protocolos y lecturas FICTICIOS.
--
-- Crea el centro «Hospital Demo Instriq» y dos cuentas con las que entrar:
--   supervisora@instriq-demo.invalid   (administra el centro)
--   enfermera@instriq-demo.invalid     (recibe las lecturas)
-- Necesita schema_v83. Antes de ejecutar, escribir una contraseña en v_clave, en el SQL Editor.
-- NO guardarla en este archivo: el repositorio es público.
--
-- Se puede volver a ejecutar: deja el ejemplo como al principio y nunca toca
-- otros centros. Las cuentas se conservan; si v_clave está vacía, también su
-- contraseña. Para quitarlo todo: centro_demo_borrar.sql.
do $$
declare
  v_clave constant text := '';  -- <- aquí, 12 caracteres o más
  v_dias constant date[] := array[(now() at time zone 'Europe/Madrid')::date, date '2027-02-16'];
  -- Los plazos cuentan desde la reunión, no desde el día en que se ejecuta:
  -- se puede dejar preparado semanas antes y el día 16 no hay que tocar nada.
  v_reunion constant date := greatest(current_date, v_dias[2]);
  -- Ids fijos: así el script solo puede tocar lo que creó él mismo.
  o constant uuid := 'de300000-0000-4000-8000-0000000000a0';
  jefa constant uuid := 'de300000-0000-4000-8000-000000000101';
  enf constant uuid := 'de300000-0000-4000-8000-000000000102';
  ws uuid; t_enf uuid; t_anes uuid; t_new uuid;
  d_check uuid; d_check1 uuid; d_check2 uuid; d_rec uuid; d_rec1 uuid; d_cole uuid; d_cole1 uuid; d_mue uuid; d_mue1 uuid;
  b_lap uuid; b_lap1 uuid; b_gen uuid; b_gen1 uuid; tarjeta uuid; tarjeta1 uuid; cir uuid; proc uuid; plan uuid;
  esp uuid; ficha uuid; ficha1 uuid; dia date;
  -- El resto del equipo no puede iniciar sesión.
  p uuid[] := array(select ('de300000-0000-4000-8000-00000000000' || i)::uuid from generate_series(1, 8) i);
  nombres text[] := array['Marta Soler', 'Jordi Vidal', 'Laia Ferrer', 'Carla Muñoz', 'Pau Serra', 'Núria Roca', 'Àlex Martín', 'Irene Costa'];
begin
  perform set_config('search_path', 'public, extensions', true);
  if v_clave = '' then
    if (select count(*) from auth.users where id in (jefa, enf)) <> 2 then
      raise exception 'Escribe una contraseña en v_clave (la primera línea después de «declare»).';
    end if;
  elsif length(v_clave) < 12 then
    raise exception 'La contraseña tiene que tener 12 caracteres o más.';
  end if;

  -- Las dos cuentas, con el correo ya confirmado.
  insert into auth.users (instance_id, id, aud, role, email, encrypted_password, email_confirmed_at, confirmation_token, recovery_token,
                          email_change_token_new, email_change, raw_app_meta_data, raw_user_meta_data, created_at, updated_at)
  select '00000000-0000-0000-0000-000000000000', c.id, 'authenticated', 'authenticated', c.email, crypt(v_clave, gen_salt('bf')), now(),
         '', '', '', '', '{"provider": "email", "providers": ["email"]}', '{}', now(), now()
  from (values (jefa, 'supervisora@instriq-demo.invalid'), (enf, 'enfermera@instriq-demo.invalid')) c(id, email)
  where v_clave <> ''
  on conflict (id) do update set encrypted_password = excluded.encrypted_password, updated_at = now();
  insert into auth.identities (id, user_id, provider_id, provider, identity_data, created_at, updated_at)
  select gen_random_uuid(), u.id, u.id::text, 'email', jsonb_build_object('sub', u.id::text, 'email', u.email, 'email_verified', true), now(), now()
  from auth.users u
  where u.id in (jefa, enf) and not exists (select 1 from auth.identities i where i.user_id = u.id);

  insert into organizations (id, name, invite_code, created_by, owner_id, org_type)
  select o, 'Hospital Demo Instriq',
         (select string_agg(substr('ABCDEFGHJKLMNPQRSTUVWXYZ23456789', get_byte(b.x, i) % 32 + 1, 1), '')
          from (select gen_random_bytes(8) as x) b, generate_series(0, 7) i),
         jefa, jefa, 'hospital'
  on conflict (id) do nothing;
  update organizations set require_second_approver = true where id = o;

  -- Empezar de cero, solo en este centro.
  perform set_config('app.bypass_profile_guard', 'on', true);
  delete from reading_confirmations where organization_id = o;
  delete from reading_assignments where organization_id = o;
  delete from reading_questions where organization_id = o;
  delete from competencies where organization_id = o;
  update instrument_technical_info set published_version_id = null where organization_id = o;
  delete from instrument_technical_info where organization_id = o;
  delete from onboarding_plans where organization_id = o;
  delete from surgical_slots where organization_id = o;
  delete from procedures where organization_id = o;
  delete from preference_cards where organization_id = o;
  delete from instrument_incidents where organization_id = o;
  delete from tray_preparation_sessions where organization_id = o;
  delete from trays where organization_id = o;
  delete from group_documents where organization_id = o;
  delete from surgeons where organization_id = o;
  delete from teams where organization_id = o;
  delete from workspaces where organization_id = o;
  delete from auth.users where id = any (p);

  -- Personas. Sin contraseña, sin correo confirmado y con un dominio que no existe.
  insert into auth.users (instance_id, id, aud, role, email, encrypted_password, confirmation_token, recovery_token,
                          email_change_token_new, email_change, raw_app_meta_data, raw_user_meta_data, created_at, updated_at)
  select '00000000-0000-0000-0000-000000000000', p[i], 'authenticated', 'authenticated', 'demo' || i || '@instriq-demo.invalid',
         '', '', '', '', '', '{}', '{}', now(), now()
  from generate_series(1, 8) i;
  insert into profiles (id, organization_id, display_name)
  select p[i], o, nombres[i] from generate_series(1, 8) i
  on conflict (id) do update set organization_id = excluded.organization_id, display_name = excluded.display_name;

  insert into profiles (id, organization_id, is_admin, display_name)
  values (jefa, o, true, 'Clara Vives'), (enf, o, false, 'Sara Molina')
  on conflict (id) do update set organization_id = excluded.organization_id, is_admin = excluded.is_admin, display_name = excluded.display_name;

  insert into teams (organization_id, name) values (o, 'Enfermería quirúrgica') returning id into t_enf;
  insert into teams (organization_id, name) values (o, 'Anestesia') returning id into t_anes;
  insert into teams (organization_id, name) values (o, 'Nuevas incorporaciones') returning id into t_new;
  insert into team_members (team_id, user_id) values
    (t_enf, p[1]), (t_enf, p[2]), (t_enf, p[3]), (t_enf, p[4]), (t_enf, enf),
    (t_anes, p[5]), (t_anes, p[6]),
    (t_new, p[7]), (t_new, p[8]);

  select id into esp from specialties where slug = 'general';
  insert into workspaces (organization_id, name, description, created_by, specialty_id)
  values (o, 'Bloque quirúrgico', 'Ejemplo de demostración con datos ficticios.', jefa, esp) returning id into ws;
  insert into workspace_team_roles (workspace_id, team_id, role) values (ws, t_enf, 'reader'), (ws, t_anes, 'reader'), (ws, t_new, 'reader');
  insert into workspace_members (workspace_id, user_id, role) values (ws, p[1], 'approver'), (ws, p[3], 'editor');

  -- 1. Verificación quirúrgica: dos versiones, la segunda pide releer.
  insert into group_documents (organization_id, workspace_id, kind, created_by) values (o, ws, 'protocol', p[1]) returning id into d_check;
  insert into group_document_versions (document_id, version_number, status, title, content, steps, author_id, approved_by, approved_at, created_at, comment)
  values (d_check, 1, 'archived', 'Verificación de seguridad quirúrgica', 'Ejemplo de demostración. Verificación en voz alta con todo el equipo.',
    '["Entrada: antes de la inducción anestésica.", "Pausa: antes de la incisión.", "Salida: antes de que el paciente deje el quirófano."]',
    p[3], p[1], now() - interval '90 days', now() - interval '92 days', 'Primera versión') returning id into d_check1;
  insert into group_document_versions (document_id, version_number, status, title, content, steps, author_id, approved_by, approved_at, created_at, comment, based_on_version_id)
  values (d_check, 2, 'published', 'Verificación de seguridad quirúrgica', 'Ejemplo de demostración. Verificación en voz alta con todo el equipo.',
    '["Entrada, antes de la inducción: identidad, procedimiento, lado, consentimiento y alergias.", "Pausa, antes de la incisión: el equipo se presenta y confirma paciente, procedimiento, lado y esterilidad del material.", "Salida, antes de dejar el quirófano: recuento, etiquetado de muestras y problemas con el material.", "Registrar quién ha dirigido cada fase."]',
    p[3], p[1], now() - interval '12 days', now() - interval '14 days', 'Se detalla cada fase y se añade el registro', d_check1) returning id into d_check2;
  update group_documents set published_version_id = d_check2 where id = d_check;

  -- 2. Recuento: publicada la 1 y la 2 esperando aprobación (para hacerlo en directo).
  insert into group_documents (organization_id, workspace_id, kind, created_by) values (o, ws, 'protocol', p[3]) returning id into d_rec;
  insert into group_document_versions (document_id, version_number, status, title, content, steps, author_id, approved_by, approved_at, created_at, related_instrument_ids, comment)
  values (d_rec, 1, 'published', 'Recuento de gasas, agujas e instrumental', 'Ejemplo de demostración. Lo hacen dos personas, en voz alta y siempre en el mismo orden.',
    '["Recuento inicial, antes de la incisión.", "Recuento antes de cerrar una cavidad.", "Recuento final, al cerrar la piel.", "Si no cuadra, avisar enseguida al equipo y buscar antes de cerrar."]',
    p[3], p[1], now() - interval '40 days', now() - interval '43 days', '["gasa-quirurgica-radiopaca", "compresa-laparotomia"]', 'Primera versión') returning id into d_rec1;
  update group_documents set published_version_id = d_rec1 where id = d_rec;
  insert into group_document_versions (document_id, version_number, status, title, content, steps, author_id, created_at, related_instrument_ids, comment, based_on_version_id)
  values (d_rec, 2, 'in_review', 'Recuento de gasas, agujas e instrumental', 'Ejemplo de demostración. Lo hacen dos personas, en voz alta y siempre en el mismo orden.',
    '["Recuento inicial, antes de la incisión.", "Recuento antes de cerrar una cavidad.", "Recuento en cada relevo de personal.", "Recuento final, al cerrar la piel.", "Si no cuadra, avisar enseguida al equipo y buscar antes de cerrar."]',
    p[3], now() - interval '1 day', '["gasa-quirurgica-radiopaca", "compresa-laparotomia"]', 'Se añade el recuento en cada relevo', d_rec1);

  -- 3. Muestras.
  insert into group_documents (organization_id, workspace_id, kind, created_by) values (o, ws, 'protocol', p[1]) returning id into d_mue;
  insert into group_document_versions (document_id, version_number, status, title, content, steps, author_id, approved_by, approved_at, created_at, comment)
  values (d_mue, 1, 'published', 'Muestras para anatomía patológica', 'Ejemplo de demostración. Evita pérdidas y errores de identificación.',
    '["Confirmar en voz alta qué muestra es y de dónde sale.", "Etiquetar el recipiente, no la tapa, delante del equipo.", "Comprobar si va en fresco o en fijador.", "Registrar la entrega."]',
    p[3], p[1], now() - interval '30 days', now() - interval '31 days', 'Primera versión') returning id into d_mue1;
  update group_documents set published_version_id = d_mue1 where id = d_mue;

  -- Fechas de revisión: una caducada, una que toca pronto y una lejana.
  update group_documents set review_interval_months = 12, next_review_on = current_date - 6 where id = d_mue;
  update group_documents set review_interval_months = 12, next_review_on = v_reunion + 20 where id = d_check;
  update group_documents set review_interval_months = 24, next_review_on = v_reunion + 690 where id = d_rec;

  -- Bandejas.
  insert into trays (organization_id, workspace_id, created_by) values (o, ws, p[3]) returning id into b_lap;
  insert into tray_versions (tray_id, version_number, status, name, description, items, author_id, approved_by, approved_at, comment)
  select b_lap, 1, 'published', 'Caja de laparoscopia básica', 'Ejemplo de demostración.',
    jsonb_agg(jsonb_build_object('instrument_ref_type', 'catalog', 'instrument_ref_id', x.i, 'expected_qty', x.q, 'position', null) order by x.k),
    p[3], p[1], now() - interval '35 days', 'Primera versión'
  from (values (1, 'laparoscopio', 1), (2, 'aguja-veress', 1), (3, 'trocar', 4), (4, 'pinza-maryland', 1), (5, 'gancho-monopolar', 1),
               (6, 'aplicador-clips-laparoscopico', 1), (7, 'bolsa-extraccion-especimenes', 1)) x(k, i, q)
  returning id into b_lap1;
  update trays set published_version_id = b_lap1 where id = b_lap;
  insert into trays (organization_id, workspace_id, created_by) values (o, ws, p[3]) returning id into b_gen;
  insert into tray_versions (tray_id, version_number, status, name, description, items, author_id, approved_by, approved_at, comment)
  select b_gen, 1, 'published', 'Caja de cirugía general', 'Ejemplo de demostración.',
    jsonb_agg(jsonb_build_object('instrument_ref_type', 'catalog', 'instrument_ref_id', x.i, 'expected_qty', x.q, 'position', null) order by x.k),
    p[3], p[1], now() - interval '35 days', 'Primera versión'
  from (values (1, 'bisturi', 2), (2, 'tijera-mayo', 1), (3, 'tijera-metzenbaum', 1), (4, 'pinza-diseccion-dientes', 2), (5, 'pinza-kelly', 6),
               (6, 'pinza-kocher', 4), (7, 'pinza-backhaus', 6), (8, 'separador-farabeuf', 2), (9, 'portaagujas-mayo-hegar', 2)) x(k, i, q)
  returning id into b_gen1;
  update trays set published_version_id = b_gen1 where id = b_gen;

  -- 4. Técnica, tarjeta de preferencia y procedimiento que lo reúne todo.
  insert into group_documents (organization_id, workspace_id, kind, created_by) values (o, ws, 'technique', p[3]) returning id into d_cole;
  insert into group_document_versions (document_id, version_number, status, title, content, steps, author_id, approved_by, approved_at, created_at, related_instrument_ids, related_tray_ids, patient_positioning, specialty_id, comment)
  values (d_cole, 1, 'published', 'Colecistectomía laparoscópica', 'Ejemplo de demostración. Resumen para la instrumentista.',
    '["Neumoperitoneo y colocación de los trócares.", "Exposición y disección del triángulo hepatocístico hasta la visión crítica de seguridad.", "Clipado y sección del conducto y la arteria císticos.", "Disección de la vesícula del lecho hepático.", "Extracción en bolsa y revisión de la hemostasia.", "Recuento final y cierre."]',
    p[3], p[1], now() - interval '33 days', now() - interval '34 days', '["laparoscopio", "trocar", "pinza-maryland", "gancho-monopolar", "aplicador-clips-laparoscopico"]',
    jsonb_build_array(b_lap), 'Decúbito supino, con antitrendelenburg y ligera inclinación a la izquierda.', esp, 'Primera versión') returning id into d_cole1;
  update group_documents set published_version_id = d_cole1 where id = d_cole;

  insert into surgeons (organization_id, name) values (o, 'Dra. Elena Prats (demo)') returning id into cir;
  insert into preference_cards (organization_id, workspace_id, created_by) values (o, ws, p[3]) returning id into tarjeta;
  insert into preference_card_versions (card_id, version_number, status, surgeon_id, procedure_name, items, general_notes, validated_by_surgeon, author_id, approved_by, approved_at, comment)
  values (tarjeta, 1, 'published', cir, 'Colecistectomía laparoscópica',
    '[{"instrumentId": "laparoscopio", "customName": "Óptica de 30°", "note": "Tenerla atemperada"}, {"instrumentId": "aplicador-clips-laparoscopico", "customName": "Aplicador de clips", "note": "Abrir cuando lo pida"}, {"instrumentId": "gancho-monopolar", "customName": "Gancho monopolar", "note": null}]',
    'Ejemplo de demostración. Monitor principal a la derecha del paciente.', true, p[3], p[1], now() - interval '20 days', 'Primera versión') returning id into tarjeta1;
  update preference_cards set published_version_id = tarjeta1 where id = tarjeta;

  insert into procedures (organization_id, workspace_id, specialty_id, name, description, created_by)
  values (o, ws, esp, 'Colecistectomía laparoscópica', 'Ejemplo de demostración.', p[1]) returning id into proc;
  insert into procedure_items (procedure_id, item_type, item_id, position) values
    (proc, 'group_document', d_cole, 0), (proc, 'tray', b_lap, 1), (proc, 'preference_card', tarjeta, 2);

  -- Agenda: el día en que se ejecuta y el de la reunión.
  for dia in select distinct unnest(v_dias) loop
    insert into surgical_slots (organization_id, workspace_id, surgeon_id, preference_card_id, document_id, tray_id, procedure_id, procedure_name, location, starts_at, ends_at, created_by)
    values
      (o, ws, cir, tarjeta, d_cole, b_lap, proc, 'Colecistectomía laparoscópica', 'Quirófano 1', (dia + time '08:30') at time zone 'Europe/Madrid', (dia + time '10:00') at time zone 'Europe/Madrid', p[1]),
      (o, ws, cir, null, null, b_gen, null, 'Hernia inguinal', 'Quirófano 1', (dia + time '17:00') at time zone 'Europe/Madrid', (dia + time '18:30') at time zone 'Europe/Madrid', p[1]);
  end loop;

  -- Incidencias: una abierta, una por verificar y dos cerradas.
  insert into instrument_incidents (organization_id, workspace_id, instrument_ref_type, instrument_ref_id, severity, status, description,
                                    root_cause, corrective_action, reported_by, resolved_by, resolved_at, verified_by, verified_at, verification_notes, created_at) values
    (o, ws, 'catalog', 'pinza-kelly', 'medium', 'open', 'La cremallera no aguanta cerrada en el primer diente.',
      null, null, p[3], null, null, null, null, null, now() - interval '2 days'),
    (o, ws, 'catalog', 'laparoscopio', 'high', 'resolved', 'Imagen borrosa: marca en la lente distal.',
      'Golpe al retirarla de la caja sin protector.', 'Óptica enviada a reparar y protector de punta añadido a la caja.', p[2], p[1], now() - interval '5 days', null, null, null, now() - interval '9 days'),
    (o, ws, 'catalog', 'tijera-metzenbaum', 'low', 'verified', 'No corta bien en la punta.',
      'Desgaste por el uso.', 'Afilada y añadida a la revisión trimestral.', p[4], p[1], now() - interval '24 days', jefa, now() - interval '17 days', 'Probada en dos cirugías sin problemas.', now() - interval '28 days'),
    (o, ws, 'catalog', 'trocar', 'medium', 'verified', 'Faltaba un trocar al abrir la caja.',
      'Recuento incompleto al montar la caja.', 'Recuento de la caja con doble firma.', p[2], p[1], now() - interval '48 days', jefa, now() - interval '41 days', 'Cuatro semanas sin faltas.', now() - interval '52 days');

  -- Lecturas: leído, pendiente y versión antigua.
  insert into reading_assignments (organization_id, workspace_id, ref_type, ref_id, team_id, due_date, assigned_by) values
    (o, ws, 'group_document', d_check, t_enf, v_reunion + 14, jefa), (o, ws, 'group_document', d_check, t_anes, v_reunion + 14, jefa),
    (o, ws, 'group_document', d_rec, t_enf, v_reunion + 7, jefa);
  insert into reading_confirmations (organization_id, ref_type, ref_id, version_id, version_number, user_id, confirmed_at) values
    (o, 'group_document', d_check, d_check1, 1, p[1], now() - interval '85 days'), (o, 'group_document', d_check, d_check1, 1, p[2], now() - interval '84 days'),
    (o, 'group_document', d_check, d_check1, 1, p[4], now() - interval '80 days'), (o, 'group_document', d_check, d_check1, 1, p[5], now() - interval '79 days'),
    (o, 'group_document', d_check, d_check2, 2, p[1], now() - interval '11 days'), (o, 'group_document', d_check, d_check2, 2, p[2], now() - interval '9 days'),
    (o, 'group_document', d_check, d_check2, 2, p[3], now() - interval '8 days'),
    (o, 'group_document', d_rec, d_rec1, 1, p[1], now() - interval '38 days'), (o, 'group_document', d_rec, d_rec1, 1, p[2], now() - interval '37 days'),
    (o, 'group_document', d_rec, d_rec1, 1, p[3], now() - interval '37 days'),
    (o, 'group_document', d_check, d_check2, 2, p[8], now() - interval '3 days'), (o, 'group_document', d_rec, d_rec1, 1, p[8], now() - interval '3 days'),
    (o, 'group_document', d_mue, d_mue1, 1, p[8], now() - interval '2 days'), (o, 'group_document', d_check, d_check2, 2, p[7], now() - interval '1 day');

  -- Preguntas de comprensión en el recuento. Valen para la versión 1 y la 2:
  -- en directo se aprueba la 2 y salen al confirmar la lectura.
  insert into reading_questions (organization_id, ref_type, ref_id, questions) values (o, 'group_document', d_rec,
    '[{"question": "¿Quién hace el recuento?", "options": ["Una sola persona, en silencio", "Dos personas, en voz alta", "Quien esté libre en ese momento"], "correct": 1},
      {"question": "¿Qué hay que hacer antes de cerrar una cavidad?", "options": ["Un recuento", "Nada: basta con el recuento final", "Retirar el instrumental de la mesa"], "correct": 0},
      {"question": "El recuento no cuadra. ¿Qué haces?", "options": ["Anotarlo y seguir", "Repetirlo al acabar la cirugía", "Avisar enseguida al equipo y buscar antes de cerrar"], "correct": 2}]');
  update reading_confirmations set quiz_total = 3 where organization_id = o and ref_id = d_rec;

  -- Competencias: dos al día, una que caduca pronto y una de la versión antigua.
  insert into competencies (organization_id, workspace_id, user_id, ref_type, ref_id, title, version_number, validated_by, validated_at, valid_until) values
    (o, ws, enf, 'tray', b_lap, 'Caja de laparoscopia básica', 1, jefa, now() - interval '20 days', v_reunion + 700),
    (o, ws, p[3], 'group_document', d_cole, 'Colecistectomía laparoscópica', 1, p[1], now() - interval '25 days', v_reunion + 340),
    (o, ws, p[4], 'tray', b_gen, 'Caja de cirugía general', 1, p[1], now() - interval '30 days', v_reunion + 12),
    (o, ws, p[2], 'group_document', d_check, 'Verificación de seguridad quirúrgica', 1, p[1], now() - interval '80 days', v_reunion + 280);

  -- Mantenimiento de la óptica: toca pocos días después de la reunión.
  insert into instrument_technical_info (organization_id, workspace_id, instrument_ref_type, instrument_ref_id, created_by)
  values (o, ws, 'catalog', 'laparoscopio', p[3]) returning id into ficha;
  insert into instrument_technical_info_versions (info_id, version_number, status, maintenance_notes, maintenance_interval_days, last_maintenance_at, author_id, approved_by, approved_at, comment)
  values (ficha, 1, 'published', 'Ejemplo de demostración. Revisar la lente distal, la imagen y la entrada de luz.', 180, v_reunion - 175, p[3], p[1], now() - interval '35 days', 'Primera versión') returning id into ficha1;
  update instrument_technical_info set published_version_id = ficha1 where id = ficha;

  insert into onboarding_plans (organization_id, name, created_by) values (o, 'Acogida en el bloque quirúrgico', jefa) returning id into plan;
  insert into onboarding_plan_items (plan_id, ref_type, ref_id, position) values
    (plan, 'group_document', d_check, 0), (plan, 'group_document', d_rec, 1), (plan, 'group_document', d_mue, 2), (plan, 'tray', b_gen, 3);
  insert into onboarding_plan_assignments (plan_id, user_id, due_date, assigned_by, assigned_at) values
    (plan, p[7], v_reunion + 21, jefa, now() - interval '2 days'), (plan, p[8], v_reunion + 14, jefa, now() - interval '6 days');
end $$;

-- Tiene que dar 10 personas, 4 documentos, 2 bandejas, 14 lecturas, 4 incidencias, 3 preguntas,
-- 4 competencias y 1 mantenimiento.
select (select count(*) from profiles where organization_id = o.id) as personas,
       (select count(*) from group_documents where organization_id = o.id) as documentos,
       (select count(*) from trays where organization_id = o.id) as bandejas,
       (select count(*) from reading_confirmations where organization_id = o.id) as lecturas,
       (select count(*) from instrument_incidents where organization_id = o.id) as incidencias,
       (select coalesce(sum(jsonb_array_length(questions)), 0) from reading_questions where organization_id = o.id) as preguntas,
       (select count(*) from competencies where organization_id = o.id) as competencias,
       (select count(*) from instrument_technical_info where organization_id = o.id) as mantenimientos
from organizations o where o.id = 'de300000-0000-4000-8000-0000000000a0';
