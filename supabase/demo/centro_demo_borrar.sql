-- Quita el centro de demostración, sus dos cuentas y las personas ficticias
-- (centro_demo.sql). No toca nada más.
do $$
declare
  v_centro constant uuid := 'de300000-0000-4000-8000-0000000000a0';
begin
  if exists (select 1 from profiles pr join auth.users u on u.id = pr.id
             where pr.organization_id = v_centro and u.email not like '%@instriq-demo.invalid') then
    raise exception 'Alguien más se ha unido al centro de demostración: no borro nada.';
  end if;
  perform set_config('app.bypass_profile_guard', 'on', true);
  delete from organizations where id = v_centro;
  delete from auth.users where email like '%@instriq-demo.invalid' and id::text like 'de300000-0000-4000-8000-%';
end $$;
select not exists (select 1 from organizations where id = 'de300000-0000-4000-8000-0000000000a0') as centro_borrado,
       not exists (select 1 from auth.users where email like '%@instriq-demo.invalid') as cuentas_borradas;
