import 'package:cross_file/cross_file.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../models/group_document_version.dart';
import '../models/tray.dart';
import 'auth_service.dart';
import 'connectivity_service.dart';
import 'offline_cache_service.dart';
import 'profile_service.dart';
import 'sync_queue_service.dart';
import '../utils/strip_exif.dart';

/// CRUD y workflow (borrador -> en revisión -> publicada -> archivada) de
/// bandejas de instrumental. Calcado de [GroupDocumentService], vía
/// funciones `security definer` en Supabase (ver
/// supabase/schema_v15_clinical_knowledge_model.sql) para que la validación
/// de permisos viva en un único sitio de confianza.
///
/// Offline (EPIC 7 / ADR-003): mismo principio que [GroupDocumentService] --
/// abrir un borrador nuevo a partir de una versión publicada ([startEditing])
/// exige conexión, pero crear una bandeja vacía ([createTray]) y seguir
/// editando un borrador ya abierto ([saveDraft]/[submitForReview]) puede
/// encolarse sin conexión vía [SyncQueueService]. La lectura ([fetchTrays])
/// cae a [OfflineCacheService] cuando no hay red.
class TrayService {
  TrayService._();
  static final TrayService instance = TrayService._();

  SupabaseClient get _client => Supabase.instance.client;

  static const _bucket = 'tray-photos';
  static const _publishedJoin = '*, published_version:published_version_id(*)';

  List<Tray> _trays = [];

  /// true si el último [fetchTrays] sirvió de [OfflineCacheService] en vez de
  /// red (sin conexión, o la petición falló por un problema de red). La UI la
  /// lee justo después para decidir si mostrar el aviso offline.
  bool traysFromCache = false;
  DateTime? traysCachedAt;

  void clear() {
    _trays = [];
  }

  List<Tray> traysOfWorkspace(String workspaceId) =>
      _trays.where((t) => t.workspaceId == workspaceId).toList();

  Future<void> fetchTrays(String workspaceId) async {
    Future<void> fallbackToCache() async {
      final cached = await OfflineCacheService.instance.getCachedTrays(workspaceId);
      traysFromCache = true;
      traysCachedAt = cached?.cachedAt;
      final fetched = cached?.data ?? [];
      _trays = [
        ..._trays.where((t) => t.workspaceId != workspaceId),
        ...fetched,
      ];
    }

    if (!ConnectivityService.instance.isOnline.value) {
      await fallbackToCache();
      return;
    }
    try {
      final rows = await _client.from('trays').select(_publishedJoin).eq('workspace_id', workspaceId);
      final fetched = (rows as List<dynamic>).map((r) => Tray.fromRow(r as Map<String, dynamic>)).toList();
      fetched.sort((a, b) => (a.publishedVersion?.name ?? '').compareTo(b.publishedVersion?.name ?? ''));
      traysFromCache = false;
      traysCachedAt = null;
      _trays = [
        ..._trays.where((t) => t.workspaceId != workspaceId),
        ...fetched,
      ];
      await OfflineCacheService.instance.cacheTrays(workspaceId, fetched);
    } catch (e) {
      if (!ConnectivityService.isNetworkError(e)) rethrow;
      await fallbackToCache();
    }
  }

  Tray? trayById(String id) {
    for (final t in _trays) {
      if (t.id == id) return t;
    }
    return null;
  }

  Future<Tray> fetchTray(String id) async {
    final known = trayById(id);
    if (known != null && !ConnectivityService.instance.isOnline.value) return known;
    try {
      final row = await _client.from('trays').select(_publishedJoin).eq('id', id).single();
      return Tray.fromRow(row);
    } catch (e) {
      if (known == null || !ConnectivityService.isNetworkError(e)) rethrow;
      return known;
    }
  }

  Future<List<TrayVersion>> fetchVersionHistory(String trayId) async {
    final rows = await _client
        .from('tray_versions')
        .select()
        .eq('tray_id', trayId)
        .order('version_number', ascending: false);
    return (rows as List<dynamic>).map((r) => TrayVersion.fromRow(r as Map<String, dynamic>)).toList();
  }

  /// Crea una bandeja nueva con su primera versión en borrador.
  Future<TrayVersion> createTray(String workspaceId) async {
    if (!ConnectivityService.instance.isOnline.value) {
      return SyncQueueService.instance.queueCreateTray(workspaceId);
    }
    final versionRow = await _client.rpc('create_tray', params: {'p_workspace_id': workspaceId});
    return TrayVersion.fromRow(versionRow as Map<String, dynamic>);
  }

  /// Devuelve el borrador propio en curso para [tray] si existe, o crea uno
  /// nuevo a partir de la versión publicada.
  Future<TrayVersion> startEditing(Tray tray) async {
    final userId = AuthService.instance.currentUser?.id;
    if (userId == null) {
      throw StateError('Tu usuario no pertenece a ningún grupo todavía.');
    }
    final existing = await _client
        .from('tray_versions')
        .select()
        .eq('tray_id', tray.id)
        .eq('author_id', userId)
        .inFilter('status', ['draft', 'in_review'])
        .order('version_number', ascending: false)
        .limit(1)
        .maybeSingle();
    if (existing != null) {
      final version = TrayVersion.fromRow(existing);
      // Ver la nota equivalente en GroupDocumentService.startEditing: una
      // versión en revisión no es continuable (la política de UPDATE exige
      // status = 'draft'), así que hay que avisar aquí, no dejar que falle
      // al guardar con un error de Postgres críptico.
      if (version.status == GroupDocumentVersionStatus.inReview) {
        throw StateError('Ya tienes una versión enviada a revisión: no se puede editar hasta que se apruebe, se rechace o se retire.');
      }
      return version;
    }

    final published = tray.publishedVersion;
    if (published == null) {
      throw StateError('Esta bandeja todavía no tiene una versión publicada.');
    }
    final versions = await fetchVersionHistory(tray.id);
    final nextVersionNumber =
        versions.isEmpty ? 1 : versions.map((v) => v.versionNumber).reduce((a, b) => a > b ? a : b) + 1;

    final versionRow = await _client
        .from('tray_versions')
        .insert({
          'tray_id': tray.id,
          'version_number': nextVersionNumber,
          'status': GroupDocumentVersionStatus.draft.dbValue,
          'name': published.name,
          'specialty_id': published.specialtyId,
          'description': published.description,
          'photo_paths': published.photoPaths,
          'items': published.items.map((i) => i.toJson()).toList(),
          'observations': published.observations,
          'author_id': userId,
          'based_on_version_id': published.id,
        })
        .select()
        .single();
    return TrayVersion.fromRow(versionRow);
  }

  Future<TrayVersion> saveDraft(TrayVersion version) async {
    if (!ConnectivityService.instance.isOnline.value || SyncQueueService.instance.isPendingLocalId(version.id)) {
      // Un id "local_..." significa que ni la bandeja llegó a crearse en el
      // servidor todavía (createTray también está en cola): no hay fila real
      // que actualizar, así que esto también se encola.
      return SyncQueueService.instance.queueSaveTrayDraft(version);
    }
    try {
      final row =
          await _client.from('tray_versions').update(version.toRow()).eq('id', version.id).select().single();
      return TrayVersion.fromRow(row);
    } catch (e) {
      if (!ConnectivityService.isNetworkError(e)) rethrow;
      return SyncQueueService.instance.queueSaveTrayDraft(version);
    }
  }

  Future<void> submitForReview(String versionId) async {
    if (!ConnectivityService.instance.isOnline.value || SyncQueueService.instance.isPendingLocalId(versionId)) {
      return SyncQueueService.instance.queueSubmitTrayForReview(versionId);
    }
    try {
      await _client.rpc('submit_tray_version_for_review', params: {'p_version_id': versionId});
    } catch (e) {
      if (!ConnectivityService.isNetworkError(e)) rethrow;
      await SyncQueueService.instance.queueSubmitTrayForReview(versionId);
    }
  }

  Future<void> approve(String versionId, {String? comment}) async {
    await _client.rpc('approve_tray_version', params: {
      'p_version_id': versionId,
      'p_review_comment': comment,
    });
  }

  Future<void> reject(String versionId, {String? comment}) async {
    await _client.rpc('reject_tray_version', params: {
      'p_version_id': versionId,
      'p_review_comment': comment,
    });
  }

  Future<String> restore(String versionId) async {
    final newId = await _client.rpc('restore_tray_version', params: {'p_version_id': versionId});
    return newId as String;
  }

  /// Versiones en revisión de todo el grupo, para la cola de aprobación.
  Future<List<TrayVersion>> fetchReviewQueue() async {
    final rows = await _client
        .from('tray_versions')
        .select()
        .eq('status', GroupDocumentVersionStatus.inReview.dbValue)
        .order('created_at');
    return (rows as List<dynamic>).map((r) => TrayVersion.fromRow(r as Map<String, dynamic>)).toList();
  }

  /// Nombre del espacio de cada bandeja, para mostrar contexto en la cola de revisión.
  Future<Map<String, String>> fetchWorkspaceNamesForTrays(List<String> trayIds) async {
    if (trayIds.isEmpty) return {};
    final rows = await _client.from('trays').select('id, workspaces(name)').inFilter('id', trayIds);
    final result = <String, String>{};
    for (final r in (rows as List<dynamic>)) {
      final row = r as Map<String, dynamic>;
      final workspaceRow = row['workspaces'] as Map<String, dynamic>?;
      if (workspaceRow?['name'] != null) {
        result[row['id'] as String] = workspaceRow!['name'] as String;
      }
    }
    return result;
  }

  /// Duplica la definición publicada de [trayId] en una bandeja nueva, como
  /// primer borrador — no copia fotos (viven en Storage atadas al tray_id
  /// original, fuera de alcance de EPIC 4 · Bandejas 2.0).
  Future<TrayVersion> duplicateTray(String trayId) async {
    final versionRow = await _client.rpc('duplicate_tray', params: {'p_tray_id': trayId});
    return TrayVersion.fromRow(versionRow as Map<String, dynamic>);
  }

  /// Adopta una bandeja de la Biblioteca Pública como punto de partida de una
  /// bandeja propia (ADR-001 §0 / EPIC 9 "adopción de organización sobre
  /// contenido público", ver schema_v42_tray_adoption.sql). Crea una bandeja
  /// PRIVADA nueva marcada como `synced` con el origen -- nunca modifica ni
  /// depende de la bandeja pública en sí.
  Future<TrayVersion> adoptPublicTray({required String publicTrayId, required String workspaceId}) async {
    final versionRow = await _client.rpc('adopt_public_tray', params: {
      'p_public_tray_id': publicTrayId,
      'p_workspace_id': workspaceId,
    });
    return TrayVersion.fromRow(versionRow as Map<String, dynamic>);
  }

  /// Bandejas PUBLICADAS de un espacio de una organización hermana de la
  /// misma cadena (ver schema_v65_hospital_groups.sql) -- consulta directa,
  /// sin estado ni caché offline: a diferencia de [fetchTrays], esto nunca
  /// debe terminar en [OfflineCacheService] (contaminaría el caché local del
  /// dispositivo con contenido clínico de OTRA organización).
  Future<List<Tray>> fetchGroupSiblingTrays(String workspaceId) async {
    final rows = await _client.from('trays').select(_publishedJoin).eq('workspace_id', workspaceId);
    return (rows as List<dynamic>).map((r) => Tray.fromRow(r as Map<String, dynamic>)).toList();
  }

  /// Importa una bandeja PUBLICADA de una organización hermana de la misma
  /// cadena como borrador propio (ver schema_v65_hospital_groups.sql,
  /// `adopt_group_tray`). A diferencia de [adoptPublicTray], es una copia
  /// puntual sin seguimiento de origen -- nunca se marca `synced` ni queda
  /// ligada a `upstream_public_tray_id` (esas columnas son solo para
  /// contenido de la Biblioteca Pública).
  Future<TrayVersion> adoptGroupTray({required String sourceTrayId, required String targetWorkspaceId}) async {
    final versionRow = await _client.rpc('adopt_group_tray', params: {
      'p_source_tray_id': sourceTrayId,
      'p_target_workspace_id': targetWorkspaceId,
    });
    return TrayVersion.fromRow(versionRow as Map<String, dynamic>);
  }

  /// "Dejar de seguir": deja de avisar de actualizaciones del origen público,
  /// sin perder de dónde vino la bandeja (ver comentario en
  /// schema_v42_tray_adoption.sql). Acción irreversible desde el cliente.
  Future<void> stopFollowingUpstream(String trayId) async {
    await _client.rpc('stop_following_public_tray', params: {'p_tray_id': trayId});
  }

  /// "Actualizar": solo tiene sentido si la bandeja está `synced` (si ya
  /// está `customized`, el cliente debe ofrecer "Revisar cambios" en vez de
  /// esto -- fuera de alcance de esta primera ronda, ver ADR-001 §5). Trae el
  /// contenido ACTUAL del origen público al borrador propio en curso (o crea
  /// uno); nunca publica sola, sigue exigiendo "Enviar a revisión" como
  /// cualquier otro cambio.
  Future<TrayVersion> updateFromUpstream(String trayId) async {
    final versionRow = await _client.rpc('update_tray_from_upstream', params: {'p_tray_id': trayId});
    return TrayVersion.fromRow(versionRow as Map<String, dynamic>);
  }

  Future<void> deleteTray(String id) async {
    await _client.from('trays').delete().eq('id', id);
    _trays.removeWhere((t) => t.id == id);
  }

  /// Sube una foto de la bandeja al bucket privado `tray-photos`, con la ruta
  /// convenida `{organization_id}/{workspace_id}/{tray_id}/{filename}` (ver
  /// schema_v15 / can_access_tray_photo). Devuelve el path guardado, que hay
  /// que añadir a [TrayVersion.photoPaths] y persistir con [saveDraft].
  ///
  /// Recibe un [XFile] (lo que devuelve `image_picker`) y sube sus bytes con
  /// `uploadBinary` en vez de envolverlo en un `dart:io.File` y usar
  /// `upload`: en Flutter Web, `XFile.path` es una blob: URL, no una ruta de
  /// disco real, así que un `File` construido a partir de ella no sirve para
  /// nada -- bug real que rompía esta subida en Web, encontrado al construir
  /// el escaneo OCR (ver `OcrService`, que recibe `XFile` por el mismo
  /// motivo). `uploadBinary` funciona igual en todas las plataformas porque
  /// solo necesita los bytes, nunca una ruta de disco.
  Future<String> uploadPhoto({
    required String trayId,
    required String workspaceId,
    required XFile file,
  }) async {
    final organizationId = ProfileService.instance.organizationId;
    if (organizationId == null) {
      throw StateError('Tu usuario no pertenece a ningún grupo todavía.');
    }
    // file.name (no file.path): en Web, path es una blob: URL sin extensión.
    final ext = _extensionOf(file.name);
    final fileName = '${DateTime.now().microsecondsSinceEpoch}.$ext';
    final path = '$organizationId/$workspaceId/$trayId/$fileName';
    final bytes = stripExif(await file.readAsBytes());
    await _client.storage.from(_bucket).uploadBinary(path, bytes, fileOptions: const FileOptions(upsert: true));
    return path;
  }

  String _extensionOf(String path) {
    final dot = path.lastIndexOf('.');
    if (dot == -1 || dot == path.length - 1) return 'jpg';
    return path.substring(dot + 1).toLowerCase();
  }

  /// El bucket es privado: la foto se muestra con una URL firmada de vida
  /// corta, resuelta cada vez que se necesita (mismo patrón que
  /// [CustomInstrumentService.getVariantPhotoUrl]).
  Future<String> getPhotoUrl(String photoPath) {
    return _client.storage.from(_bucket).createSignedUrl(photoPath, 3600);
  }

  Future<void> deletePhoto(String photoPath) async {
    await _client.storage.from(_bucket).remove([photoPath]);
  }
}
