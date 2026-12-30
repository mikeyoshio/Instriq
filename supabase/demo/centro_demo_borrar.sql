-- Quita el centro de demostración y sus personas ficticias (centro_demo.sql).
-- Las dos cuentas reales quedan sin centro; se eliminan desde la app.
do $$
declare
  o uuid; n int;
  p uuid[] := array(select ('de300000-0000-4000-8000-00000000000' || i)::uuid from generate_series(1, 8) i);
begin
  select count(*) into n from organizations where name = 'Hospital Demo Instriq' and created_at >= '2026-12-30';
  if n <> 1 then raise exception 'Tiene que haber un solo centro de demostración y hay %.', n; end if;
  select id into o from organizations where name = 'Hospital Demo Instriq' and created_at >= '2026-12-30';
  if (select count(*) from profiles where organization_id = o and id <> all (p)) > 2 then
    raise exception 'En ese centro hay más cuentas reales de las previstas: no borro nada.';
  end if;
  perform set_config('app.bypass_profile_guard', 'on', true);
  delete from auth.users where id = any (p);
  delete from organizations where id = o;
end $$;
select not exists (select 1 from organizations where name = 'Hospital Demo Instriq') as centro_borrado,
       not exists (select 1 from auth.users where email like '%@instriq-demo.invalid') as personas_borradas;
