// Cada prueba dice qué debería pasar en una base segura. Uso: node attack.mjs [max_version]
import {load} from './load.mjs';
const {db,fails}=await load(+(process.argv[2]||999)); if(fails.length) console.log('CARGA:',fails);
if(+(process.argv[2]||999)<78){ console.log('(preparación: se arreglan las 3 altas para poder montar el escenario)');
 await db.exec(`do $x$ declare d text; begin for d in select pg_get_functiondef(oid) from pg_proc where proname in ('register_hospital','join_hospital_with_code','accept_invitation') loop execute replace(d,'AS $function$',E'AS $function$\n#variable_conflict use_column'); end loop; end $x$`); }
const U={}; const uid=n=>U[n];
for(const n of ['adminA','apprA','editA','readA','adminB','userB','loose','mfaA']) U[n]=(await db.query(`insert into auth.users(email) values('${n}@x.test') returning id`)).rows[0].id;
async function as(name,sql,params=[],{aal='aal1',role='authenticated'}={}){
  await db.exec('begin');
  try{ await db.query(`select set_config('request.jwt.claims',$1,true)`,[JSON.stringify(name?{sub:U[name],role,aal}:{role:'anon'})]);
    await db.exec(`set local role ${name?role:'anon'}`);
    const r=await db.query(sql,params); await db.exec('commit'); return {rows:r.rows,n:r.affectedRows};
  }catch(e){ await db.exec('rollback'); return {err:e.message,rows:[],n:0}; } }
const sys=async(s,p=[])=>(await db.query(s,p)).rows;
const must=async(...a)=>{const r=await as(...a); if(r.err) throw new Error('PREPARACION '+a[1]+' -> '+r.err); return r.rows;};
let bad=0; const t=(name,ok,extra='')=>{ if(!ok) bad++; console.log((ok?'  ok     ':'  FALLA  ')+name+(extra?'  ['+extra+']':'')); };

// --- escenario: dos centros
const A=(await must('adminA',`select * from register_hospital('Centro A','Ada')`))[0];
const B=(await must('adminB',`select * from register_hospital('Centro B','Bea')`))[0];
for(const n of ['apprA','editA','readA','mfaA']) await must(n,`select * from join_hospital_with_code($1,$2)`,[A.invite_code,n]);
await must('userB',`select * from join_hospital_with_code($1,'userB')`,[B.invite_code]);
const ws=async(who,org,name)=>(await must(who,`insert into workspaces(organization_id,name) values($1,$2) returning id`,[org,name]))[0].id;
const W=await ws('adminA',A.id,'Quirofano A'), W2=await ws('adminA',A.id,'Otro espacio A'), WB=await ws('adminB',B.id,'Quirofano B');
for(const [n,r] of [['apprA','approver'],['editA','editor'],['readA','reader'],['mfaA','approver']]) await must('adminA',`insert into workspace_members(workspace_id,user_id,role) values($1,$2,$3)`,[W,uid(n),r]);
const teamA=(await must('adminA',`insert into teams(organization_id,name) values($1,'Equipo A') returning id`,[A.id]))[0].id;
await must('adminA',`insert into team_members(team_id,user_id) values($1,$2)`,[teamA,uid('readA')]);
const teamB=(await must('adminB',`insert into teams(organization_id,name) values($1,'Equipo B') returning id`,[B.id]))[0].id;
const card=(await must('editA',`select * from create_preference_card($1)`,[W]))[0];
await must('editA',`update preference_card_versions set procedure_name='Colecistectomia' where id=$1`,[card.id]);
await must('editA',`select submit_preference_card_version_for_review($1)`,[card.id]);
await must('apprA',`select approve_preference_card_version($1)`,[card.id]);
const newDoc=async(w,who='editA',ap='apprA')=>{const v=(await must(who,`select * from create_group_document('protocol',$1)`,[w]))[0]; await must(who,`update group_document_versions set title='Protocolo' where id=$1`,[v.id]); await must(who,`select submit_group_document_version_for_review($1)`,[v.id]); await must(ap,`select approve_group_document_version($1)`,[v.id]); return v;};
let doc; try{doc=await newDoc(W);}catch(e){console.log(e.message); process.exit(1);}
const docW2=await newDoc(W2,'adminA','adminA');

console.log('\n1. Auditoría y avisos');
let r=await as(null,`select log_audit_event($1,'reading_assigned','reading',null,null,$2)`,[B.id,{title:'falso',user_ids:[uid('userB')]}]);
t('un anónimo no puede escribir en la auditoría',!!r.err,r.err||'');
r=await as('editA',`select log_audit_event($1,'reading_assigned','reading',null,null,'{}')`,[B.id]);
t('un usuario no puede escribir en la auditoría de otro centro',!!r.err,r.err||'');
await must('apprA',`select assign_reading('group_document',$1,$2,$3)`,[doc.document_id,[teamA,teamB],[uid('userB'),uid('readA')]]);
let m=(await sys(`select metadata m from audit_log where action='reading_assigned' and actor_id=$1 order by created_at desc limit 1`,[uid('apprA')]))[0].m;
t('assign_reading no apunta destinatarios de otro centro',!m.team_ids.includes(teamB)&&!m.user_ids.includes(uid('userB'))&&m.user_ids.includes(uid('readA')));

console.log('\n2. Aprobación');
r=await as('editA',`update preference_card_versions set procedure_name='CAMBIADO' where id=$1`,[card.id]);
t('editor no cambia una tarjeta publicada',(await sys(`select procedure_name p from preference_card_versions where id=$1`,[card.id]))[0].p==='Colecistectomia');
await sys(`update preference_card_versions set procedure_name='Colecistectomia' where id=$1`,[card.id]);
r=await as('editA',`insert into preference_card_versions(card_id,version_number,status,procedure_name,author_id,approved_by,approved_at) values($1,50,'archived','x',$2,$3,now())`,[card.card_id,uid('editA'),uid('apprA')]);
t('editor no inserta una versión ya aprobada en nombre de otra persona',!!r.err,r.err||'');
r=await as('editA',`insert into preference_card_versions(card_id,version_number,status,procedure_name,author_id) values($1,51,'draft','Borrador',$2) returning id`,[card.card_id,uid('editA')]);
t('editor SI puede crear su borrador de tarjeta',!r.err,r.err||''); const cd=r.rows[0]?.id;
r=await as('editA',`update preference_card_versions set general_notes='hola' where id=$1`,[cd]); t('editor SI puede guardar su borrador',r.n===1,r.err||'');
r=await as('editA',`update preference_cards set published_version_id=$1 where id=$2`,[cd,card.card_id]);
t('editor no publica su borrador cambiando la cabecera',(await sys(`select published_version_id p from preference_cards where id=$1`,[card.card_id]))[0].p===card.id);
await sys(`update preference_cards set published_version_id=$1 where id=$2`,[card.id,card.card_id]);
r=await as('readA',`select id from preference_card_versions where id=$1`,[cd]); t('lector no ve borradores de tarjetas',r.rows.length===0);
r=await as('readA',`select id from preference_card_versions where id=$1`,[card.id]); t('lector SI ve la tarjeta publicada',r.rows.length===1);
r=await as('editA',`update preference_card_versions set validated_by_surgeon=true where id=$1`,[card.id]); t('la casilla "validada" de las apps ya instaladas SI funciona',r.n===1,r.err||'');
const st=(await as('editA',`insert into instrument_sterilization_methods(instrument_ref_type,instrument_ref_id,organization_id,workspace_id,created_by) values('catalog','x',$1,$2,$3) returning id`,[A.id,W,uid('editA')]));
if(st.err) console.log('   (esterilización: '+st.err+')'); else{
 const sv=await as('editA',`insert into instrument_sterilization_method_versions(method_id,version_number,status,method,author_id) values($1,1,'draft','vapor',$2) returning id`,[st.rows[0].id,uid('editA')]);
 if(sv.err) console.log('   (esterilización v: '+sv.err+')'); else {
 await as('editA',`update instrument_sterilization_methods set published_version_id=$1 where id=$2`,[sv.rows[0].id,st.rows[0].id]);
 t('editor no publica su método de esterilización sin aprobar',(await sys(`select published_version_id p from instrument_sterilization_methods where id=$1`,[st.rows[0].id]))[0].p===null);}}

console.log('\n3. Leído y entendido');
await must('readA',`select confirm_reading('group_document',$1)`,[doc.document_id]);
await must('readA',`select confirm_reading('group_document',$1)`,[doc.document_id]);
t('confirmar dos veces deja un solo registro de auditoría',(await sys(`select count(*)::int c from audit_log where action='reading_confirmed' and actor_id=$1`,[uid('readA')]))[0].c===1);
r=await as('editA',`insert into group_document_versions(document_id,version_number,status,title,author_id,approved_at,approved_by,minor_change) values($1,99,'draft','x',$2,now(),$3,true) returning id`,[doc.document_id,uid('editA'),uid('apprA')]);
let s=(await must('readA',`select * from my_reading_state('group_document',$1)`,[doc.document_id]))[0];
t('un borrador con aprobación falsa no invalida las lecturas de todos',s.state==='ok','estado '+s.state+', mínima '+s.min_version);
const dr=(await sys(`select minor_change m, approved_at a from group_document_versions where document_id=$1 and version_number=99`,[doc.document_id]))[0];
t('el autor no puede marcar su versión como cambio menor',!dr||dr.m===false);
r=await as('readA',`select confirm_reading('group_document',$1,7)`,[doc.document_id]); t('confirmar una versión que ya no es la publicada se rechaza',!!r.err&&!/does not exist/.test(r.err),r.err||'');
await must('adminA',`select assign_reading('group_document',$1,'{}',$2)`,[docW2.document_id,[uid('readA')]]);
r=await as('readA',`select * from my_pending_readings()`); t('no aparece el título de un espacio al que no se tiene acceso',!r.err&&!r.rows.some(x=>x.ref_id===docW2.document_id));
r=await as('readA',`select * from my_reading_state('group_document',$1)`,[docW2.document_id]); t('ni su estado de lectura',r.rows.length===0);
r=await as('editA',`select * from reading_assignments`); t('una persona no ve a quién se asignan lecturas ajenas',r.rows.length===0,r.rows.length+' filas');
r=await as('userB',`select confirm_reading('group_document',$1)`,[doc.document_id]); t('otro centro no puede confirmar',!!r.err);
r=await as('adminB',`select * from reading_status('group_document',$1)`,[doc.document_id]); t('otro centro no ve quién ha leído',!!r.err);
r=await as('readA',`select * from reading_status('group_document',$1)`,[doc.document_id]); t('un lector no ve quién ha leído',!!r.err);
r=await as('apprA',`select * from reading_status('group_document',$1)`,[doc.document_id]); t('quien aprueba SI ve quién ha leído',r.rows.length===1&&r.rows[0].state==='ok',r.err||'');
const plan=(await must('apprA',`select save_onboarding_plan(null,'Acogida',$1) id`,[JSON.stringify([{ref_type:'group_document',ref_id:doc.document_id}])]))[0].id;
await must('apprA',`select assign_onboarding_plan($1,$2)`,[plan,uid('editA')]);
r=await as('editA',`select * from my_pending_readings()`); t('el plan de acogida SI llega a la persona',r.rows.length===1,r.err||'');
r=await as('apprA',`select id,name,(select count(*) from onboarding_plan_items i where i.plan_id=p.id)::int n from onboarding_plans p`); t('la supervisión SI ve los planes con su contenido',r.rows.length===1&&r.rows[0].n===1,r.err||'');
r=await as('adminB',`select * from onboarding_progress($1)`,[plan]); t('otro centro no ve el progreso del plan',r.rows.length===0);

console.log('\n4. Personas y cuentas');
await must('adminA',`insert into team_members(team_id,user_id) values($1,$2)`,[teamA,uid('userB')]).catch(()=>{});
r=await as('apprA',`select * from reading_status('group_document',$1)`,[doc.document_id]); t('añadir a mano a alguien de otro centro no revela su nombre',!r.rows.some(x=>x.user_id===uid('userB')));
r=await as('loose',`insert into profiles(id,organization_id,is_admin) values($1,$2,true)`,[uid('loose'),A.id]); t('una cuenta nueva no se da de alta sola como administradora',!!r.err,r.err||'');
r=await as('adminB',`update organizations set group_id=gen_random_uuid() where id=$1`,[B.id]); t('no se puede cambiar de grupo de hospitales por la API',!!r.err&&!/foreign key/.test(r.err),r.err||'');
await must('adminA',`select remove_hospital_member($1)`,[uid('readA')]);
r=await as('readA',`select id from group_document_versions where document_id=$1`,[doc.document_id]); t('una persona expulsada pierde el acceso a los protocolos',r.rows.length===0,r.rows.length+' versiones visibles');
r=await as('readA',`select id from preference_card_versions`); t('... y a las tarjetas',r.rows.length===0);
t('... y no queda en equipos, espacios ni asignaciones',(await sys(`select (select count(*) from team_members where user_id=$1)+(select count(*) from workspace_members where user_id=$1)+(select count(*) from reading_assignments where user_id=$1) c`,[uid('readA')]))[0].c==0);
t('... pero se conserva su lectura como evidencia',(await sys(`select count(*)::int c from reading_confirmations where user_id=$1`,[uid('readA')]))[0].c===1);
await sys(`insert into auth.mfa_factors(user_id,status) values($1,'verified')`,[uid('mfaA')]);
r=await as('mfaA',`select * from reading_status('group_document',$1)`,[doc.document_id]); t('con MFA y sin código, los RPC no responden',!!r.err,r.err||'');
r=await as('mfaA',`select * from reading_confirmations`); t('... ni las tablas de lecturas',r.rows.length===0);
r=await as('mfaA',`select export_my_account_data()`); t('... ni la exportación de datos',!!r.err,r.err||'');
r=await as('mfaA',`select delete_my_account()`); t('... ni el borrado de la cuenta',!!r.err&&(await sys(`select 1 from auth.users where id=$1`,[uid('mfaA')])).length===1,r.err||'');
r=await as('mfaA',`select * from reading_status('group_document',$1)`,[doc.document_id],{aal:'aal2'}); t('con el código puesto SI funcionan',!r.err,r.err||'');
r=await as('editA',`select export_my_account_data() d`); t('la exportación RGPD funciona e incluye las lecturas',!r.err&&!!r.rows[0].d.reading_confirmations,r.err||'');
r=await as('editA',`select delete_my_account()`); t('borrar la cuenta SI funciona',!r.err,r.err||'');
r=await as('adminB',`select * from team_learning_progress($1)`,[teamB]); t('el progreso de un equipo SI funciona',!r.err,r.err||'');
r=await as('adminB',`select record_usage_event('view',p_ref_type=>'catalog',p_ref_id=>'x')`); t('registrar una vista SI funciona',!r.err,r.err||'');
const inv=(await as('adminB',`select * from create_invitation($1,'loose@x.test','reader')`,[WB])).rows[0];
r=await as('loose',`select * from accept_invitation($1,'Loose')`,[inv.token]); t('aceptar una invitación SI funciona',!r.err,r.err||'');
r=await as('loose',`select * from my_workspace_role($1) r`,[WB]); t('... y da el rol invitado',r.rows[0]?.r==='reader');
const tr=await as('adminB',`select * from create_tray($1)`,[WB]); const tv=tr.rows[0];
r=await as('adminB',`update tray_versions set name='Safata' where id=$1`,[tv?.id]); t('guardar un borrador de bandeja SI funciona',r.n===1,tr.err||r.err||'');
await as('adminB',`select submit_tray_version_for_review($1)`,[tv?.id]); r=await as('adminB',`select approve_tray_version($1)`,[tv?.id]); t('aprobar una bandeja SI funciona',!r.err,r.err||'');
r=await as('adminB',`update tray_versions set name='x' where id=$1`,[tv?.id]); t('una bandeja publicada no se edita directamente',r.n!==1);
r=await as('adminB',`insert into catalog_community_photos(instrument_ref_type,instrument_ref_id,photo_path,submitted_by,consent_accepted,status) values('catalog','x','p.jpg',$1,true,'pending') returning id`,[uid('adminB')]);
if(r.err) console.log('   (foto: '+r.err+')'); else { r=await as('adminB',`select review_community_photo($1,true)`,[r.rows[0].id]); t('la administración de un centro no aprueba fotos del catálogo público',!!r.err,r.err||''); }
for(const n of ['userB','loose']) await must('adminB',`select remove_hospital_member($1)`,[uid(n)]);
r=await as('adminB',`select delete_my_account()`); t('quien es propietario sin nadie más SI puede borrar cuenta y centro',!r.err,r.err||'');
r=await as('adminA',`select delete_my_account()`); t('quien es propietario con gente no puede',!!r.err);
console.log(`\n${bad} fallos`); process.exit(bad?1:0);
