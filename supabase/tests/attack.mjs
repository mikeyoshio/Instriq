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

if(+(process.argv[2]||999)>=81){
console.log('\n3b. Fecha de revisión y segunda persona (v81)');
const nextOn=async id=>(await sys(`select next_review_on::text d, review_interval_months m from group_documents where id=$1`,[id]))[0];
for(const n of ['editA','readA','adminB']){ r=await as(n,`select set_document_review($1,12)`,[doc.document_id]); t(n+' no pone fecha de revisión',!!r.err,r.err||''); }
r=await as('editA',`update group_documents set next_review_on='2099-01-01',review_interval_months=1 where id=$1`,[doc.document_id]); t('ni escribiendo la columna a mano',(await nextOn(doc.document_id)).d===null,r.err||'');
r=await as('apprA',`update group_documents set next_review_on='2099-01-01' where id=$1`,[doc.document_id]); t('ni quien aprueba, a mano',(await nextOn(doc.document_id)).d===null,r.err||'');
for(const m of [0,-1,61]){ r=await as('apprA',`select set_document_review($1,$2)`,[doc.document_id,m]); t('plazo '+m+' rechazado',!!r.err); }
r=await as('apprA',`select set_document_review($1,1)`,[doc.document_id]); t('quien aprueba SI pone fecha',!r.err&&(await nextOn(doc.document_id)).m===1,r.err||'');
r=await as('apprA',`select * from my_documents_to_review()`); t('a 31 días todavía no avisa, a 30 o menos sí',r.rows.length===((await sys(`select (next_review_on<=current_date+30)::int x from group_documents where id=$1`,[doc.document_id]))[0].x),r.err||'');
await sys(`update group_documents set next_review_on=current_date-3 where id=$1`,[doc.document_id]);
r=await as('apprA',`select * from my_documents_to_review()`); t('caducado SI sale a quien aprueba',r.rows.length===1&&r.rows[0].title==='Protocolo',r.err||'');
for(const n of ['editA','readA','adminB']){ r=await as(n,`select * from my_documents_to_review()`); t('... y no a '+n,!r.err&&r.rows.length===0,r.err||''); }
r=await as(null,`select * from my_documents_to_review()`); t('... ni a un anónimo',!!r.err);
await must('apprA',`select set_document_review($1,1)`,[doc.document_id]);
t('«sigue vigente» renueva la fecha y queda en la auditoría',(await sys(`select (next_review_on>current_date) ok from group_documents where id=$1`,[doc.document_id]))[0].ok&&(await sys(`select count(*)::int c from audit_log where action='document_reviewed' and entity_id=$1`,[doc.document_id]))[0].c===1);
const draft=async who=>{const v=(await must(who,`insert into group_document_versions(document_id,version_number,status,title,author_id) select $1::uuid,max(version_number)+1,'draft','Protocolo',$2::uuid from group_document_versions where document_id=$1::uuid returning id`,[doc.document_id,uid(who)]))[0].id; await must(who,`select submit_group_document_version_for_review($1)`,[v]); return v;};
await sys(`update group_documents set next_review_on=current_date-3 where id=$1`,[doc.document_id]);
await must('apprA',`select approve_group_document_version($1)`,[await draft('apprA')]);
t('sin la opción, quien aprueba SI puede aprobar lo suyo; y publicar renueva la fecha',(await sys(`select (next_review_on>current_date) ok from group_documents where id=$1`,[doc.document_id]))[0].ok);
for(const n of ['apprA','editA','readA']){ r=await as(n,`select set_require_second_approver(true)`); t(n+' no activa la segunda persona',!!r.err,r.err||''); }
r=await as('adminA',`update organizations set require_second_approver=true where id=$1`,[A.id]); t('ni la administración escribiendo la columna a mano',!!r.err,r.err||'');
await must('adminA',`select set_require_second_approver(true)`);
t('la administración SI la activa, solo en su centro y con registro',(await sys(`select string_agg(name,',') n from organizations where require_second_approver`))[0].n==='Centro A'&&(await sys(`select count(*)::int c from audit_log where action='second_approver_changed'`))[0].c===1);
let own=await draft('apprA');
r=await as('apprA',`select approve_group_document_version($1)`,[own]); t('con la opción, el autor no aprueba lo suyo',/altra persona/.test(r.err||''),r.err||'');
t('... y la versión anterior sigue publicada',(await sys(`select count(*)::int c from group_document_versions v join group_documents d on d.published_version_id=v.id where d.id=$1 and v.status='published' and v.id<>$2`,[doc.document_id,own]))[0].c===1);
r=await as('adminA',`select approve_group_document_version($1)`,[own]); t('... pero otra persona SI',!r.err,r.err||'');
const own2=(await must('adminA',`select * from create_tray($1)`,[W]))[0]; await must('adminA',`update tray_versions set name='S' where id=$1`,[own2.id]); await must('adminA',`select submit_tray_version_for_review($1)`,[own2.id]);
r=await as('adminA',`select approve_tray_version($1)`,[own2.id]); t('tampoco la administración, en bandejas',/altra persona/.test(r.err||''),r.err||'');
const own3=(await must('apprA',`select * from create_preference_card($1)`,[W]))[0]; await must('apprA',`update preference_card_versions set procedure_name='C' where id=$1`,[own3.id]); await must('apprA',`select submit_preference_card_version_for_review($1)`,[own3.id]);
r=await as('apprA',`select approve_preference_card_version($1)`,[own3.id]); t('ni en tarjetas',/altra persona/.test(r.err||''),r.err||'');
const own4=await as('apprA',`select * from create_custom_instrument($1)`,[W]); if(own4.err) console.log('   (instrumento: '+own4.err+')'); else { const i4=own4.rows[0].id; await as('apprA',`update custom_instrument_versions set name='I' where id=$1`,[i4]); await as('apprA',`select submit_custom_instrument_version_for_review($1)`,[i4]);
 r=await as('apprA',`select approve_custom_instrument_version($1)`,[i4]); t('ni en instrumental propio',/altra persona/.test(r.err||''),r.err||''); }
const own5=await as('apprA',`select * from create_sterilization_method('catalog','x',$1,$2,'vapor')`,[A.id,W]); if(own5.err) console.log('   (esterilización: '+own5.err+')'); else { const v5=(await sys(`select id from instrument_sterilization_method_versions where author_id=$1 order by created_at desc limit 1`,[uid('apprA')]))[0]?.id; await as('apprA',`select submit_sterilization_method_version_for_review($1)`,[v5]);
 r=await as('apprA',`select approve_sterilization_method_version($1)`,[v5]); t('ni en esterilización',/altra persona/.test(r.err||''),r.err||''); }
await must('adminA',`select set_require_second_approver(false)`);
}

if((await sys(`select to_regclass('public.reading_questions') is not null ok`))[0].ok){
console.log('\n3c. Preguntas de comprensión (v82)');
const Q=[{question:' ¿Quién cuenta? ',options:['Nadie','Dos personas'],correct:1},{question:'¿Cuándo?',options:['Antes','Al cerrar','Nunca'],correct:0}];
const setQ=(who,q,id=docQ.document_id)=>as(who,`select set_reading_questions('group_document',$1,$2)`,[id,JSON.stringify(q)]);
const conf=(who,a)=>as(who,`select confirm_reading('group_document',$1,null,$2)`,[docQ.document_id,a]);
const docQ=await newDoc(W);
for(const n of ['editA','readA','adminB']){ r=await setQ(n,Q); t(n+' no escribe preguntas',!!r.err,r.err||''); }
const q0=Q[0]; for(const [n,q] of [['no es lista',{}],['6 preguntas',Array(6).fill(q0)],['sin texto',[{...q0,question:'  '}]],['1 respuesta',[{...q0,options:['a'],correct:0}]],['5 respuestas',[{...q0,options:['a','b','c','d','e']}]],['respuesta vacía',[{...q0,options:['a',' ']}]],['correcta fuera de rango',[{...q0,correct:2}]],['correcta negativa',[{...q0,correct:-1}]],['sin correcta',[{question:'x',options:['a','b']}]],['opción que no es texto',[{...q0,options:['a',null]}]]]){ r=await setQ('apprA',q); t('rechaza: '+n,!!r.err&&!/null value|cannot/.test(r.err),r.err||''); }
r=await setQ('apprA',Q); t('quien aprueba SI las escribe',!r.err,r.err||'');
for(const n of ['readA','apprA','adminA','adminB']){ r=await as(n,`select * from reading_questions`); t(n+' no lee la tabla con las respuestas',!!r.err||r.rows.length===0,r.err||''); }
r=await as('readA',`select reading_quiz('group_document',$1) q`,[docQ.document_id]); t('el lector ve preguntas y opciones, sin la correcta',r.rows[0]?.q.length===2&&r.rows[0].q[0].question==='¿Quién cuenta?'&&!JSON.stringify(r.rows[0].q).includes('correct'),r.err||'');
for(const n of ['readA','editA','adminB']){ r=await as(n,`select reading_questions_for_edit('group_document',$1)`,[docQ.document_id]); t(n+' no ve las respuestas',!!r.err,r.err||''); }
for(const n of ['adminB',null]){ r=await as(n,`select reading_quiz('group_document',$1)`,[docQ.document_id]); t((n||'un anónimo')+' no ve las preguntas',!!r.err,r.err||''); }
r=await as('mfaA',`select reading_quiz('group_document',$1)`,[docQ.document_id]); t('un miembro sin MFA configurado SI ve las preguntas',!r.err,r.err||'');
const nConf=async()=>(await sys(`select count(*)::int c from reading_confirmations where ref_id=$1`,[docQ.document_id]))[0].c;
r=await as('readA',`select confirm_reading('group_document',$1)`,[docQ.document_id]); t('una app antigua recibe un aviso claro',/Actualitza Instriq/.test(r.err||''),r.err||'');
for(const a of [[1],[1,0,0],[],[0,0],[1,null],[null,null],[1,9]]){ r=await conf('readA',a); t('respuestas '+JSON.stringify(a)+' no confirman',!!r.err,r.err||''); }
r=await as('readA',`select confirm_reading('group_document',$1,null,'[5:6]={1,0}'::int[])`,[docQ.document_id]); t('un vector con otros índices no rompe nada',!r.err,r.err||'');
await sys(`delete from reading_confirmations where ref_id=$1`,[docQ.document_id]);
t('los fallos no dejan rastro en la auditoría',(await sys(`select count(*)::int c from audit_log where action='reading_confirmed' and entity_id=$1`,[docQ.document_id]))[0].c===1&&await nConf()===0);
r=await conf('readA',[1,0]); t('todo correcto SI confirma y guarda cuántas',!r.err&&(await sys(`select quiz_total q from reading_confirmations where ref_id=$1`,[docQ.document_id]))[0]?.q===2,r.err||'');
r=await as('readA',`update reading_confirmations set quiz_total=99 where ref_id=$1`,[docQ.document_id]); t('nadie se pone la nota a mano',(await sys(`select quiz_total q from reading_confirmations where ref_id=$1`,[docQ.document_id]))[0].q===2,r.err||'');
await must('apprA',`select assign_reading('group_document',$1,$2,$3)`,[docQ.document_id,[],[uid('readA')]]);
r=await as('apprA',`select * from reading_status('group_document',$1)`,[docQ.document_id]); t('la supervisión lo ve',r.rows[0]?.quiz_total===2,r.err||'');
r=await as('readA',`select * from reading_status('group_document',$1)`,[docQ.document_id]); t('... y el lector no ve la lista',!!r.err);
t('las preguntas no van a la auditoría',!JSON.stringify(await sys(`select metadata from audit_log where action='reading_questions_changed'`)).includes('cuenta'));
r=await as('readA',`select export_my_account_data() d`); t('la exportación RGPD incluye el resultado',r.rows[0]?.d.reading_confirmations.some(x=>x.quiz_total===2),r.err||'');
r=await setQ('apprA',[]); t('quitar las preguntas',!r.err&&(await sys(`select count(*)::int c from reading_questions`))[0].c===0,r.err||'');
r=await as('editA',`select confirm_reading('group_document',$1)`,[docQ.document_id]); t('... y vuelve a confirmarse sin responder',!r.err&&await nConf()===2,r.err||'');
await sys(`delete from reading_confirmations where ref_id=$1`,[docQ.document_id]);
}

if((await sys(`select to_regclass('public.competencies') is not null ok`))[0].ok){
console.log('\n3d. PDF original, competencias y mantenimiento (v83)');
const d1=await newDoc(W), U1='11111111-1111-4111-8111-111111111111', U2='22222222-2222-4222-8222-222222222222';
const path1=`${A.id}/${W}/${d1.document_id}/${U1}.pdf`, path2=`${A.id}/${W}/${d1.document_id}/${U2}.pdf`;
const up=(who,name)=>as(who,`insert into storage.objects(bucket_id,name) values('document-files',$1)`,[name]);
const see=async(who,name)=>(await as(who,`select name from storage.objects where bucket_id='document-files' and name=$1`,[name])).rows.length;
for(const n of ['readA','adminB',null]){ r=await up(n,path1); t((n||'un anónimo')+' no sube un PDF',!!r.err,r.err||''); }
for(const [n,x] of [['otra carpeta',`${A.id}/${W}/x.pdf`],['otro documento de otro centro',`${B.id}/${WB}/${d1.document_id}/${U1}.pdf`],['otra extensión',path1.replace('.pdf','.html')],['ruta con ..',`${A.id}/${W}/${d1.document_id}/../${U1}.pdf`]]){ r=await up('editA',x); t('ni el editor en '+n,!!r.err); }
r=await up('editA',path1); t('el editor SI lo sube',!r.err,r.err||''); await must('editA',`insert into storage.objects(bucket_id,name) values('document-files',$1)`,[path2]);
await sys(`insert into storage.objects(bucket_id,name) values('document-files',$1)`,[`${B.id}/${WB}/${d1.document_id}/${U2}.pdf`]);
t('un lector no lo ve mientras no está publicado',await see('readA',path1)===0); t('... ni otro centro',await see('adminB',path1)===0);
const pos=(who,doc,base)=>as(who,`insert into group_document_versions(document_id,version_number,status,title,author_id,based_on_version_id) select $1::uuid,(select max(version_number)+1 from group_document_versions where document_id=$1::uuid),'draft','Protocolo',$2::uuid,$3::uuid returning *`,[doc,uid(who),base]);
let e1=(await pos('editA',d1.document_id,d1.id)).rows[0];
r=await as('editA',`update group_document_versions set attachment_path=$1,attachment_name='x' where id=$2`,[`${B.id}/${WB}/${d1.document_id}/${U2}.pdf`,e1.id]); t('no se puede apuntar al PDF de otro centro',!!r.err,r.err||'');
r=await as('editA',`update group_document_versions set attachment_path=$1,attachment_name='Original.pdf',consumables='[{"name":"gasa"}]',patient_positioning='supino',anesthesia_notes='general',related_suture_ids='["s1"]' where id=$2`,[path1,e1.id]); t('adjuntarlo al borrador',!r.err&&r.n===1,r.err||'');
await must('editA',`select submit_group_document_version_for_review($1)`,[e1.id]);
t('en revisión: quien aprueba SI lo ve, el lector no',await see('apprA',path1)===1&&await see('readA',path1)===0);
await must('apprA',`select approve_group_document_version($1)`,[e1.id]);
t('publicado: el lector SI lo ve, otro centro no, anónimo no',await see('readA',path1)===1&&await see('adminB',path1)===0&&await see(null,path1)===0); t('... y el que nadie usa no',await see('readA',path2)===0);
await as('editA',`delete from storage.objects where name=$1`,[path1]); await as('apprA',`update storage.objects set name='x' where name=$1`,[path1]); t('nadie lo borra ni lo cambia',await see('readA',path1)===1);
const e2=(await pos('editA',d1.document_id,e1.id)).rows[0];
t('editar conserva PDF, consumibles, posición, anestesia y suturas',e2?.attachment_path===path1&&e2.attachment_name==='Original.pdf'&&e2.consumables[0]?.name==='gasa'&&e2.patient_positioning==='supino'&&e2.anesthesia_notes==='general'&&e2.related_suture_ids[0]==='s1');
r=await as('editA',`update group_document_versions set attachment_path=null,consumables='[]' where id=$1 returning attachment_name,consumables`,[e2.id]); t('... y quien edita SI los puede quitar',!r.err&&r.rows[0].attachment_name===null&&r.rows[0].consumables.length===0,r.err||'');
const rs=(await must('editA',`select restore_group_document_version($1) id`,[e1.id]))[0].id; t('restaurar también los conserva',(await sys(`select patient_positioning p from group_document_versions where id=$1`,[rs]))[0].p==='supino');
const dB=await newDoc(WB,'adminB','adminB'); r=await pos('adminB',dB.document_id,e1.id); t('basarse en una versión de otro centro no copia nada',!r.rows[0]?.attachment_path&&!r.rows[0]?.patient_positioning,r.err||'');

const val=(who,u,ref=d1.document_id,until=null)=>as(who,`select validate_competency($1,'group_document',$2,$3)`,[uid(u),ref,until]);
for(const n of ['editA','readA','adminB',null]){ r=await val(n,'readA'); t((n||'un anónimo')+' no valida competencias',!!r.err,r.err||''); }
r=await val('apprA','apprA'); t('nadie se valida a sí mismo',!!r.err,r.err||'');
r=await val('apprA','userB'); t('ni a alguien de otro centro',!!r.err,r.err||'');
r=await val('apprA','readA',docW2.document_id); t('ni sobre un espacio donde no aprueba',!!r.err,r.err||'');
r=await val('apprA','readA',d1.document_id,'2020-01-01'); t('ni con caducidad pasada',!!r.err,r.err||'');
r=await val('apprA','readA'); t('quien aprueba SI',!r.err,r.err||''); await val('apprA','readA'); await must('apprA',`select validate_competency($1,'group_document',$2)`,[uid('editA'),d1.document_id]);
const comp=async who=>(await as(who,`select * from list_competencies()`)).rows;
let cs=await comp('readA'); t('cada uno ve solo las suyas, sin poder tocarlas',cs.length===1&&cs[0].user_id===uid('readA')&&cs[0].validated_by_name==='apprA'&&cs[0].state==='ok'&&!cs[0].can_manage);
t('quien aprueba ve las del espacio; otro centro, ninguna',(await comp('apprA')).length===2&&(await comp('adminB')).length===0);
r=await as('readA',`select * from competencies`); t('lo mismo leyendo la tabla',r.rows.length===1); for(const s of [`insert into competencies select * from competencies`,`update competencies set valid_until='2099-01-01'`,`delete from competencies`]){ r=await as('readA',s); t('tabla protegida: '+s.slice(0,6),!!r.err,r.err||''); }
r=await as('readA',`select revoke_competency($1)`,[cs[0].id]); t('no se la retira uno mismo',!!r.err); r=await as('adminB',`select revoke_competency($1)`,[cs[0].id]); t('ni otro centro',!!r.err);
await sys(`update competencies set valid_until=current_date-1 where id=$1`,[cs[0].id]); t('caducada',(await comp('readA'))[0].state==='expired'); await sys(`update competencies set valid_until=null where id=$1`,[cs[0].id]);
const e3=(await pos('editA',d1.document_id,e1.id)).rows[0]; await must('editA',`select submit_group_document_version_for_review($1)`,[e3.id]); await must('apprA',`select approve_group_document_version($1)`,[e3.id]);
t('tras un cambio importante pide volver a validarla',(await comp('readA'))[0].state==='outdated');
r=await as('readA',`select export_my_account_data() d`); t('la exportación RGPD las incluye',r.rows[0]?.d.competencies?.length===1&&!!r.rows[0].d.reading_confirmations,r.err||'');
r=await as('apprA',`select revoke_competency($1)`,[cs[0].id]); t('quien aprueba SI la retira, con registro',!r.err&&(await comp('readA')).length===0&&(await sys(`select count(*)::int c from audit_log where action like 'competency_%'`))[0].c===4,r.err||'');
await sys(`delete from competencies`);

const mk=async(org,w,interval,last)=>{const i=(await sys(`insert into instrument_technical_info(instrument_ref_type,instrument_ref_id,organization_id,workspace_id) values('catalog','m'||gen_random_uuid(),$1,$2) returning id`,[org,w]))[0].id; const v=(await sys(`insert into instrument_technical_info_versions(info_id,version_number,status,maintenance_interval_days,last_maintenance_at,approved_at) values($1,1,'published',$2,current_date-$3::int,now()-interval '1 year') returning id`,[i,interval,last]))[0].id; await sys(`update instrument_technical_info set published_version_id=$1 where id=$2`,[v,i]); return i;};
const late=await mk(A.id,W,90,100), soon=await mk(A.id,W,90,60), far=await mk(A.id,W,90,59), noDate=await mk(A.id,W,90,null), none=await mk(A.id,W,null,500), zero=await mk(A.id,W,0,500), otherB=await mk(B.id,WB,90,100), pub=await mk(null,null,90,100);
const due=async who=>(await as(who,`select info_id from my_maintenance_due()`)).rows.map(x=>x.info_id).sort().join();
t('avisa de lo vencido y de los próximos 30 días',await due('editA')===[late,soon,noDate].sort().join()); t('... cada centro lo suyo, y no a quien solo lee',await due('adminB')===otherB&&await due('readA')==='');
for(const [n,i] of [['readA',late],['adminB',late],['editA',otherB],['editA',pub],['editA',none]]){ r=await as(n,`select record_maintenance($1)`,[i]); t('no apunta mantenimiento: '+n,!!r.err,r.err||''); }
r=await as('editA',`select record_maintenance($1)`,[late]); t('el editor SI lo apunta, desaparece del aviso y queda registrado',!r.err&&!(await due('editA')).includes(late)&&(await sys(`select count(*)::int c from audit_log where action='maintenance_recorded'`))[0].c===1,r.err||'');
// Los dos ficheros se pueden volver a ejecutar sin romper nada.
for(const f of ['schema_v82_reading_questions.sql','schema_v83_originals_competencies_maintenance.sql']){ let e=''; try{ const out=await db.exec((await import('node:fs')).readFileSync('../'+f,'utf8')); const v=out.at(-1).rows[0]; e=Object.entries(v).filter(([k,x])=>x!==true&&k!=='documents_a_repassar').map(([k])=>k).join(); }catch(x){ e=x.message; } t('se puede repetir y da todo true: '+f,!e,e); }
}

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
