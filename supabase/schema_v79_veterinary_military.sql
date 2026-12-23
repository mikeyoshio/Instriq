-- schema_v79: Instriq per a qualsevol lloc amb instrumental quirúrgic.
-- Especialitats noves (Specialty.veterinaria i .militar a
-- lib/models/instrument.dart) i tipus de centre nous (lib/models/org_type.dart).
-- Executar abans de publicar la versió de l'app que els mostra: sense això,
-- crear un centre veterinari o militar fallaria.
insert into specialties (slug, label) values
  ('veterinaria', 'Veterinaria'),
  ('militar', 'Sanidad militar y de campaña')
on conflict (slug) do nothing;

alter table organizations drop constraint if exists organizations_org_type_check;
alter table organizations drop constraint if exists hospitals_org_type_check;
alter table organizations add constraint organizations_org_type_check
  check (org_type in ('hospital', 'clinica', 'universidad', 'centro_simulacion', 'fabricante', 'equipo_privado',
                      'centro_veterinario', 'sanidad_militar'));

-- Tot ha de donar `true`.
select
  (select count(*) = 2 from specialties where slug in ('veterinaria', 'militar')) as especialitats,
  (select count(*) = 1 from pg_constraint where conrelid = 'organizations'::regclass and contype = 'c'
     and pg_get_constraintdef(oid) like '%org_type%') as tipus_de_centre;
