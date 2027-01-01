import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../models/group_sibling_organization.dart';
import '../models/hospital.dart';
import '../models/work_mode.dart';
import '../utils/invite_code.dart';
import 'auth_service.dart';
import 'group_document_service.dart';
import 'offline_cache_service.dart';
import 'preference_card_service.dart';
import 'surgeon_service.dart';
import 'team_service.dart';
import 'tray_service.dart';
import 'workspace_service.dart';

class ProfileService {
  ProfileService._();
  static final ProfileService instance = ProfileService._();

  SupabaseClient get _client => Supabase.instance.client;

  String? _organizationId;
  String? _organizationName;
  String? _hospitalCif;
  String? _inviteCode;
  bool _isAdmin = false;
  bool _isOwner = false;
  String? _ownerId;
  bool _canApproveAnyWorkspace = false;
  bool _canEditAnyWorkspace = false;
  String? _groupId;
  String? _groupName;
  String? _groupCode;

  /// Reactivo a propósito: el selector de modo de trabajo de la capçalera
  /// (ver work_mode_header.dart) necesita repintarse a l'instant en cualquier
  /// punto de la app al cambiar de modo, sin pasar por un `setState` manual
  /// de cada pantalla que lo consulte.
  final ValueNotifier<WorkMode?> activeWorkModeNotifier = ValueNotifier<WorkMode?>(null);

  /// El resto del estado de esta clase (organización, `isAdmin`,
  /// `canApproveAnyWorkspace`...) son campos planos sin ningún mecanismo
  /// reactivo -- `AppShell`/`WorkModeHeader` los leen directamente en su
  /// `build()`. Al cerrar sesión, `loadProfile()` los reinicia pero nada
  /// avisa a esos widgets para que se reconstruyan (viven fuera del árbol
  /// que hace `setState` en la pantalla de Perfil), así que se quedaban
  /// mostrando la organización y las pestañas del usuario anterior hasta
  /// reiniciar la app. Se incrementa al final de cualquier método que toque
  /// ese estado (`loadProfile`, `joinHospitalWithCode`, `registerHospital`).
  final ValueNotifier<int> profileRevision = ValueNotifier<int>(0);

  String? get organizationId => _organizationId;
  String? get organizationName => _organizationName;
  String? get hospitalCif => _hospitalCif;
  String? get inviteCode => _inviteCode;
  bool get isAdmin => _isAdmin;
  bool get isOwner => _isOwner;
  String? get ownerId => _ownerId;
  bool get hasHospital => _organizationId != null;
  String? get groupId => _groupId;
  String? get groupName => _groupName;
  String? get groupCode => _groupCode;
  bool get hasGroup => _groupId != null;

  /// `true` si el usuario actual es `approver` (o `administrator`, aunque ese
  /// valor nunca se guarda como fila) en al menos un espacio de trabajo, sin
  /// importar de cuál. Junto con `isAdmin`, es la condición real para mostrar
  /// la pestaña de Actividad/cola de revisión — `isAdmin` solo no basta porque
  /// `approver` es un rol por espacio (`workspace_members`), no un flag global.
  bool get canApproveAnyWorkspace => _canApproveAnyWorkspace;

  /// `true` si el usuari actual és `editor`, `approver` o `administrator` en
  /// almenys un espai de treball -- la condició real per a "pot crear
  /// contingut en algun lloc", independentment de si és també `isAdmin`.
  /// Mateix criteri que [canApproveAnyWorkspace] (derivat del mateix query),
  /// però per al conjunt més ampli de rols que inclouen `canEdit`.
  bool get canEditAnyWorkspace => _canEditAnyWorkspace;

  Future<void> loadProfile() async {
    final user = AuthService.instance.currentUser;
    if (user == null) {
      _resetHospitalState();
      profileRevision.value++;
      return;
    }
    // Las dos consultas son independientes entre sí (la segunda solo
    // necesita user.id, ya conocido) -- se lanzan en paralelo en vez de una
    // tras otra para no duplicar la latencia de red en cada carga de perfil.
    final cache = OfflineCacheService.instance;
    final results = await Future.wait<dynamic>([
      cache.rows('profile', () => _client
          .from('profiles')
          .select(
              'organization_id, is_admin, active_work_mode, organizations(name, cif, invite_code, owner_id, group_id, hospital_groups(name, group_code))')
          .eq('id', user.id)
          .maybeSingle()),
      cache.rows('editable_roles', () => _client
          .from('workspace_members')
          .select('role')
          .eq('user_id', user.id)
          .inFilter('role', ['editor', 'approver', 'administrator'])),
    ]);
    final row = results[0] as Map<String, dynamic>?;
    final editableRoles = (results[1] as List<dynamic>? ?? const [])
        .map((r) => (r as Map<String, dynamic>)['role'] as String)
        .toSet();
    final newOrganizationId = row?['organization_id'] as String?;
    if (newOrganizationId != _organizationId) {
      _clearGroupContentCaches();
    }
    _organizationId = newOrganizationId;
    _isAdmin = row?['is_admin'] as bool? ?? false;
    final hospitalRow = row?['organizations'] as Map<String, dynamic>?;
    _organizationName = hospitalRow?['name'] as String?;
    _hospitalCif = hospitalRow?['cif'] as String?;
    _inviteCode = hospitalRow?['invite_code'] as String?;
    _ownerId = hospitalRow?['owner_id'] as String?;
    _isOwner = _ownerId == user.id;
    _groupId = hospitalRow?['group_id'] as String?;
    final groupRow = hospitalRow?['hospital_groups'] as Map<String, dynamic>?;
    _groupName = groupRow?['name'] as String?;
    _groupCode = groupRow?['group_code'] as String?;
    activeWorkModeNotifier.value = WorkModeLabel.fromDb(row?['active_work_mode'] as String?);
    _canEditAnyWorkspace = editableRoles.isNotEmpty;
    _canApproveAnyWorkspace = editableRoles.contains('approver') || editableRoles.contains('administrator');
    profileRevision.value++;
  }

  /// Guarda la preferencia de modo de trabajo (update directo a `profiles`,
  /// sin RPC ni auditoría: es solo una preferencia de visualización, no una
  /// acción sensible — ver schema_v18).
  Future<void> setActiveWorkMode(WorkMode? mode) async {
    final user = AuthService.instance.currentUser;
    if (user == null) return;
    await _client.from('profiles').update({'active_work_mode': mode?.dbValue}).eq('id', user.id);
    activeWorkModeNotifier.value = mode;
  }

  void _resetHospitalState() {
    _organizationId = null;
    _organizationName = null;
    _hospitalCif = null;
    _inviteCode = null;
    _isAdmin = false;
    _isOwner = false;
    _ownerId = null;
    _canApproveAnyWorkspace = false;
    _canEditAnyWorkspace = false;
    _groupId = null;
    _groupName = null;
    _groupCode = null;
    activeWorkModeNotifier.value = null;
    _clearGroupContentCaches();
  }

  /// Al cambiar de grupo (unirse, crear uno nuevo, cerrar sesión) hay que
  /// limpiar el caché en memoria de todo el contenido del grupo anterior:
  /// si no, un espacio/documento/tarjeta del grupo previo puede quedar
  /// cacheado y usarse por error junto con el organization_id del grupo nuevo.
  void _clearGroupContentCaches() {
    WorkspaceService.instance.clear();
    GroupDocumentService.instance.clear();
    PreferenceCardService.instance.clear();
    TrayService.instance.clear();
    SurgeonService.instance.clear();
    TeamService.instance.clear();
  }

  /// Busca el hospital por código de invitación y liga el perfil del usuario actual.
  /// Devuelve el hospital si el código es válido, o null si no existe.
  ///
  /// Vía RPC (`join_hospital_with_code`, ver schema_v31_profile_security_hardening.sql):
  /// antes esto era un `select` directo sobre `organizations` (exigía que
  /// cualquiera pudiera leer todas las organizaciones para validar un código,
  /// filtrando invite_code/cif de todo el mundo) + un `upsert` directo sobre
  /// `profiles` (sin verificación de servidor de qué columnas se tocaban).
  /// Ambos motivos de la auditoría de seguridad de 2026-08.
  Future<Hospital?> joinHospitalWithCode(String inviteCode, {String? displayName}) async {
    final user = AuthService.instance.currentUser;
    if (user == null) return null;

    final rows = await _client.rpc('join_hospital_with_code', params: {
      'p_invite_code': normalizeInviteCode(inviteCode),
      if (displayName != null && displayName.isNotEmpty) 'p_display_name': displayName,
    }) as List<dynamic>;
    if (rows.isEmpty) return null;

    final hospital = Hospital.fromRow(rows.first as Map<String, dynamic>);
    _clearGroupContentCaches();
    _organizationId = hospital.id;
    _organizationName = hospital.name;
    _hospitalCif = hospital.cif;
    _inviteCode = hospital.inviteCode;
    _ownerId = hospital.ownerId;
    _isAdmin = false;
    _isOwner = false;
    profileRevision.value++;
    return hospital;
  }

  /// Acepta una invitación por email a un espacio concreto (ver
  /// schema_v41_invitations.sql, `accept_invitation`) -- vía adicional a
  /// [joinHospitalWithCode]: el rol de espacio ya viene fijado en la propia
  /// invitación, así que aquí no hace falta un `set_workspace_member_role`
  /// posterior. Mismo criterio de actualización del estado en caché que
  /// [joinHospitalWithCode]/[registerHospital].
  Future<Hospital?> acceptInvitation(String token, {String? displayName}) async {
    final user = AuthService.instance.currentUser;
    if (user == null) return null;

    final rows = await _client.rpc('accept_invitation', params: {
      'p_token': token,
      if (displayName != null && displayName.isNotEmpty) 'p_display_name': displayName,
    }) as List<dynamic>;
    if (rows.isEmpty) return null;

    final hospital = Hospital.fromRow(rows.first as Map<String, dynamic>);
    _clearGroupContentCaches();
    _organizationId = hospital.id;
    _organizationName = hospital.name;
    _hospitalCif = hospital.cif;
    _inviteCode = hospital.inviteCode;
    _ownerId = hospital.ownerId;
    _isAdmin = false;
    _isOwner = false;
    profileRevision.value++;
    return hospital;
  }

  /// Registra un hospital nuevo (autoservicio) y lo liga como admin al usuario actual.
  ///
  /// Vía RPC (`register_hospital`, ver schema_v31_profile_security_hardening.sql):
  /// antes el `insert`+`upsert` se hacían directamente desde el cliente,
  /// confiando en que la policy de `profiles` no permitiera fijar columnas
  /// arbitrarias -- no era así (auditoría de seguridad 2026-08).
  /// [newChainName]/[existingChainCode] són mútuament excloents i opcionals:
  /// cap dels dos (per defecte) crea una organització independent, igual que
  /// sempre; [newChainName] la converteix en la primera seu d'una cadena
  /// nova (es genera un `groupCode` per a convidar-hi més seus);
  /// [existingChainCode] l'uneix a una cadena ja existent amb aquest codi.
  Future<Hospital> registerHospital({
    required String name,
    String? displayName,
    String orgType = 'hospital',
    String? newChainName,
    String? existingChainCode,
  }) async {
    final user = AuthService.instance.currentUser;
    if (user == null) throw StateError('No hay sesión activa.');

    final rows = await _client.rpc('register_hospital', params: {
      'p_name': name.trim(),
      if (displayName != null && displayName.isNotEmpty) 'p_display_name': displayName,
      'p_org_type': orgType,
      if (newChainName != null && newChainName.isNotEmpty) 'p_new_group_name': newChainName,
      if (existingChainCode != null && existingChainCode.isNotEmpty) 'p_group_code': existingChainCode,
    }) as List<dynamic>;

    final hospital = Hospital.fromRow(rows.first as Map<String, dynamic>);
    _clearGroupContentCaches();
    _organizationId = hospital.id;
    _organizationName = hospital.name;
    _hospitalCif = hospital.cif;
    _inviteCode = hospital.inviteCode;
    _ownerId = hospital.ownerId;
    _isAdmin = true;
    _isOwner = true;
    _groupId = hospital.groupId;
    _groupCode = hospital.groupCode;
    _groupName = newChainName?.trim();
    profileRevision.value++;
    return hospital;
  }

  /// Organitzacions germanes (mateixa cadena, veure [hasGroup]) -- només
  /// columnes segures (mai `inviteCode`/`cif`/`ownerId`), via
  /// `list_group_sibling_organizations` (RPC, no policy directa sobre
  /// `organizations` -- veure schema_v65_hospital_groups.sql).
  Future<List<GroupSiblingOrganization>> fetchGroupSiblingOrganizations() async {
    if (_groupId == null) return [];
    final rows = await _client.rpc('list_group_sibling_organizations') as List<dynamic>;
    return rows.map((r) => GroupSiblingOrganization.fromRow(r as Map<String, dynamic>)).toList();
  }

  /// Genera un nuevo código de invitación para el hospital actual (solo admin).
  Future<String> regenerateInviteCode() async {
    if (_organizationId == null) throw StateError('No perteneces a ningún hospital.');
    String code = generateInviteCode();
    for (var attempt = 0; attempt < 5; attempt++) {
      try {
        await _client.from('organizations').update({'invite_code': code}).eq('id', _organizationId!);
        _inviteCode = code;
        return code;
      } on PostgrestException catch (e) {
        if (e.code == '23505') {
          code = generateInviteCode();
          continue;
        }
        rethrow;
      }
    }
    throw StateError('No se pudo generar un código único. Inténtalo de nuevo.');
  }

  /// Si el centro exige que apruebe una persona distinta de quien escribe
  /// (schema_v81). Aparte de [loadProfile]: solo lo necesita la pantalla de
  /// administración, y así un fallo aquí no impide cargar el perfil.
  Future<bool> fetchRequireSecondApprover() async {
    final row = await _client
        .from('organizations')
        .select('require_second_approver')
        .eq('id', _organizationId!)
        .single();
    return row['require_second_approver'] as bool;
  }

  Future<void> setRequireSecondApprover(bool enabled) =>
      _client.rpc('set_require_second_approver', params: {'p_enabled': enabled});

  Future<List<HospitalMember>> fetchMembers() async {
    if (_organizationId == null) return [];
    final rows = await _client
        .from('profiles')
        .select('id, display_name, is_admin')
        .eq('organization_id', _organizationId!);
    return (rows as List<dynamic>)
        .map((r) => HospitalMember.fromRow(r as Map<String, dynamic>))
        .toList();
  }

  /// Expulsa a un miembro del hospital (solo admin, vía función security
  /// definer -- `remove_hospital_member`, ver
  /// schema_v31_profile_security_hardening.sql). Antes era un `update`
  /// directo sobre `profiles`: la UI ocultaba el botón para admins/propietario
  /// pero nada lo impedía en el servidor -- un admin podía expulsar a otro
  /// admin o a la propietaria/el propietario llamando la misma escritura
  /// directamente (auditoría de seguridad 2026-08). El RPC rechaza ambos
  /// casos; el error real (no capturado aquí) lo muestra la pantalla llamante.
  Future<void> removeMember(String userId) async {
    await _client.rpc('remove_hospital_member', params: {'p_user_id': userId});
  }

  /// Transfiere la propiedad del grupo a otro miembro (solo la propietaria/el
  /// propietario actual, vía función security definer).
  Future<void> transferOwnership(String newOwnerUserId) async {
    await _client.rpc('transfer_hospital_ownership', params: {'new_owner_id': newOwnerUserId});
    _isOwner = false;
  }

  /// Promueve o quita el rol de administrador/a de otro miembro del grupo
  /// (solo admin, vía función security definer). El RPC rechaza quitar el
  /// último admin de la organización — el error real (no capturado aquí) lo
  /// muestra la pantalla llamante, igual que con `transferOwnership`.
  Future<void> setHospitalAdmin(String userId, bool isAdmin) async {
    await _client.rpc('set_hospital_admin', params: {'p_user_id': userId, 'p_is_admin': isAdmin});
  }
}
