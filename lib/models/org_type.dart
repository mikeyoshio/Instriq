import '../l10n/app_localizations.dart';

/// Espejo de `organizations.org_type` (`schema_v20_organizations_rename.sql`,
/// check constraint) -- las categorías de la
/// landing ("Per a qui és", `landing/index.html`), ahora también
/// seleccionables al crear el grupo, no solo como copy de marketing.
enum OrgType {
  hospital,
  clinica,
  universidad,
  centroSimulacion,
  fabricante,
  equipoPrivado,
  centroVeterinario,
  sanidadMilitar;

  String get dbValue => switch (this) {
        OrgType.hospital => 'hospital',
        OrgType.clinica => 'clinica',
        OrgType.universidad => 'universidad',
        OrgType.centroSimulacion => 'centro_simulacion',
        OrgType.fabricante => 'fabricante',
        OrgType.equipoPrivado => 'equipo_privado',
        OrgType.centroVeterinario => 'centro_veterinario',
        OrgType.sanidadMilitar => 'sanidad_militar',
      };

  static OrgType fromDb(String value) => switch (value) {
        'clinica' => OrgType.clinica,
        'universidad' => OrgType.universidad,
        'centro_simulacion' => OrgType.centroSimulacion,
        'fabricante' => OrgType.fabricante,
        'equipo_privado' => OrgType.equipoPrivado,
        'centro_veterinario' => OrgType.centroVeterinario,
        'sanidad_militar' => OrgType.sanidadMilitar,
        _ => OrgType.hospital,
      };
}

extension OrgTypeLabel on OrgType {
  String label(AppLocalizations l10n) => switch (this) {
        OrgType.hospital => l10n.orgTypeHospital,
        OrgType.clinica => l10n.orgTypeClinica,
        OrgType.universidad => l10n.orgTypeUniversidad,
        OrgType.centroSimulacion => l10n.orgTypeCentroSimulacion,
        OrgType.fabricante => l10n.orgTypeFabricante,
        OrgType.equipoPrivado => l10n.orgTypeEquipoPrivado,
        OrgType.centroVeterinario => l10n.orgTypeCentroVeterinario,
        OrgType.sanidadMilitar => l10n.orgTypeSanidadMilitar,
      };
}
