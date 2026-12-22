// Rèplica local de les migracions (Postgres embegut, sense tocar Supabase).
//   cd supabase/tests && npm install && node load.mjs && node attack.mjs
// load.mjs desa una instantània fins a v77 (snap77.tar) perquè attack.mjs vagi ràpid.
import { PGlite } from '@electric-sql/pglite';
import { pgcrypto } from '@electric-sql/pglite/contrib/pgcrypto';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
export const DIR=path.resolve(path.dirname(fileURLToPath(import.meta.url)),'..');
const STUB=`
create role anon nologin; create role authenticated nologin; create role service_role nologin bypassrls;
create schema auth; create schema storage; create schema vault; create schema net; create schema extensions;
create table auth.users(id uuid primary key default gen_random_uuid(), email text, created_at timestamptz default now(), last_sign_in_at timestamptz, raw_user_meta_data jsonb, email_confirmed_at timestamptz, is_anonymous boolean default false);
create table auth.mfa_factors(id uuid default gen_random_uuid(), user_id uuid, status text);
create table auth.sessions(id uuid default gen_random_uuid(), user_id uuid, created_at timestamptz default now(), ip inet, user_agent text);
create function auth.jwt() returns jsonb language sql stable as $$ select coalesce(nullif(current_setting('request.jwt.claims',true),''),'{}')::jsonb $$;
create function auth.uid() returns uuid language sql stable as $$ select (auth.jwt()->>'sub')::uuid $$;
create function auth.role() returns text language sql stable as $$ select auth.jwt()->>'role' $$;
create table storage.buckets(id text primary key, name text, public boolean, file_size_limit bigint, allowed_mime_types text[]);
create table storage.objects(id uuid default gen_random_uuid(), bucket_id text, name text, owner uuid, created_at timestamptz default now(), metadata jsonb);
alter table storage.objects enable row level security;
create function storage.foldername(name text) returns text[] language sql immutable as $$ select (string_to_array(name,'/'))[1:array_length(string_to_array(name,'/'),1)-1] $$;
create table vault.decrypted_secrets(name text, decrypted_secret text);
create function net.http_post(url text, body jsonb default '{}', params jsonb default '{}', headers jsonb default '{}', timeout_milliseconds int default 5000) returns bigint language sql as $$ select 1::bigint $$;
grant usage on schema public, auth, storage to anon, authenticated, service_role;
grant all on storage.objects, storage.buckets to authenticated, service_role;
alter default privileges in schema public grant all on tables to anon, authenticated, service_role;
alter default privileges in schema public grant all on sequences to anon, authenticated, service_role;
alter default privileges in schema public grant execute on functions to anon, authenticated, service_role;
`;
const num=f=>f==='schema.sql'?1:+(f.match(/_v(\d+)/)?.[1]);
const SNAP='snap77.tar';
export async function load(max=999){
  if(max>=77 && fs.existsSync(SNAP)){
    const db=await PGlite.create({extensions:{pgcrypto},loadDataDir:new Blob([fs.readFileSync(SNAP)])}); const fails=[];
    for(const f of fs.readdirSync(DIR).filter(f=>/^schema_v\d+.*\.sql$/.test(f)&&num(f)>77&&num(f)<=max).sort((a,b)=>num(a)-num(b)))
      try{ await db.exec(fs.readFileSync(path.join(DIR,f),'utf8')); }catch(e){ fails.push(f+': '+e.message+' '+(e.where||'')); try{await db.exec('rollback')}catch{} }
    return {db,fails};
  }
  const db=await PGlite.create({extensions:{pgcrypto}});
  await db.exec(STUB);
  const fails=[];
  for(const f of fs.readdirSync(DIR).filter(f=>/^schema(_v\d+.*)?\.sql$/.test(f)&&num(f)<=max).sort((a,b)=>num(a)-num(b))){
    try{ await db.exec(fs.readFileSync(path.join(DIR,f),'utf8')); }
    catch(e){ fails.push(f+': '+e.message); try{await db.exec('rollback')}catch{} }
  }
  return {db,fails};
}
if(process.argv[1].endsWith('load.mjs')){ const {db,fails}=await load(77); fs.writeFileSync('snap77.tar',Buffer.from(await (await db.dumpDataDir('none')).arrayBuffer())); console.log(fails.length?fails.join('\n'):'ok'); process.exit(fails.length?1:0); }
