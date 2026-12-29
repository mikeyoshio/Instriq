-- schema_v80: fora Veterinària (Instriq és instrumental de cirurgia humana).
-- Si algun centre o espai ja la fa servir, s'atura i no canvia res.
do $$
begin
  if exists (select 1 from organizations where org_type = 'centro_veterinario') then
    raise exception 'Hi ha centres registrats com a veterinaris: cal canviar-ne el tipus abans.';
  end if;
  if exists (select 1 from workspaces w join specialties s on s.id = w.specialty_id where s.slug = 'veterinaria') then
    raise exception 'Hi ha espais amb l''especialitat Veterinària: cal canviar-la abans.';
  end if;

  alter table organizations drop constraint if exists organizations_org_type_check;
  alter table organizations add constraint organizations_org_type_check
    check (org_type in ('hospital', 'clinica', 'universidad', 'centro_simulacion', 'fabricante', 'equipo_privado',
                        'sanidad_militar'));
  delete from specialties where slug = 'veterinaria';
end $$;

-- Tot ha de donar `true`.
select
  not exists (select 1 from specialties where slug = 'veterinaria') as especialitat_retirada,
  (select count(*) = 1 from pg_constraint where conrelid = 'organizations'::regclass and contype = 'c'
     and pg_get_constraintdef(oid) like '%org_type%'
     and pg_get_constraintdef(oid) not like '%veterinario%') as tipus_de_centre;
