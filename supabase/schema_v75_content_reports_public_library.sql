-- schema_v75: "Denunciar contingut" a la Biblioteca Pública (política de
-- contingut generat per usuaris de Google Play). Mateixa taula i cua que
-- "Reportar un error" (v45/v73); instrument_ref_id és l'id de l'entitat
-- pública (document, safata o instrument) i la descripció porta el títol.
alter table catalog_content_reports
  drop constraint if exists catalog_content_reports_instrument_ref_type_check;
alter table catalog_content_reports
  add constraint catalog_content_reports_instrument_ref_type_check
  check (instrument_ref_type in ('catalog', 'custom', 'position', 'guide', 'public'));
