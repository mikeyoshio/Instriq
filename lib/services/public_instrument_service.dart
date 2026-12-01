import 'package:cross_file/cross_file.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../models/public_instrument.dart';
import 'connectivity_service.dart';
import 'offline_cache_service.dart';
import 'public_versioned_content_service.dart';
import '../utils/strip_exif.dart';

class PublicInstrumentService extends PublicVersionedContentService<PublicInstrumentVersion> {
  PublicInstrumentService._();
  static final PublicInstrumentService instance = PublicInstrumentService._();

  static const _bucket = 'public-instrument-photos';

  @override
  String get versionTable => 'public_instrument_versions';
  @override
  String get submitRpcName => 'submit_public_instrument_version_for_review';
  @override
  String get approveRpcName => 'approve_public_instrument_version';
  @override
  String get rejectRpcName => 'reject_public_instrument_version';

  @override
  PublicInstrumentVersion versionFromRow(Map<String, dynamic> row) => PublicInstrumentVersion.fromRow(row);

  /// true si el darrer [fetchPublished] s'ha servit d'[OfflineCacheService]
  /// en comptes de xarxa -- mateix patró que [PublicDocumentService].
  bool lastFetchFromCache = false;
  DateTime? lastFetchCachedAt;

  /// Instruments publicats -- llista pública, llegible sense sessió (RLS:
  /// `public_instruments_select` és `using (true)`).
  Future<List<PublicInstrument>> fetchPublished() async {
    Future<List<PublicInstrument>> fallbackToCache() async {
      final cached = await OfflineCacheService.instance.getCachedPublicInstruments();
      lastFetchFromCache = true;
      lastFetchCachedAt = cached?.cachedAt;
      return cached?.data ?? [];
    }

    if (!ConnectivityService.instance.isOnline.value) return fallbackToCache();
    try {
      final rows = await client
          .from('public_instruments')
          .select('*, published_version:public_instrument_versions!published_version_id(*)')
          .not('published_version_id', 'is', null)
          .order('created_at', ascending: false);
      final fetched =
          (rows as List).map((r) => PublicInstrument.fromRow((r as Map).cast<String, dynamic>())).toList();
      lastFetchFromCache = false;
      lastFetchCachedAt = null;
      await OfflineCacheService.instance.cachePublicInstruments(fetched);
      return fetched;
    } catch (e) {
      if (!ConnectivityService.isNetworkError(e)) rethrow;
      return fallbackToCache();
    }
  }

  Future<PublicInstrument> fetchInstrument(String id) async {
    final row = await client
        .from('public_instruments')
        .select('*, published_version:public_instrument_versions!published_version_id(*)')
        .eq('id', id)
        .single();
    return PublicInstrument.fromRow(row);
  }

  Future<List<PublicInstrumentVersion>> fetchVersionHistory(String instrumentId) async {
    final rows = await client
        .from('public_instrument_versions')
        .select()
        .eq('instrument_id', instrumentId)
        .order('version_number', ascending: false);
    return (rows as List).map((r) => PublicInstrumentVersion.fromRow((r as Map).cast<String, dynamic>())).toList();
  }

  /// Crea la proposta (capçalera + primer esborrany) i retorna l'id de
  /// l'instrument -- mateix patró que `create_public_tray`.
  Future<String> createDraft() async {
    final result = await client.rpc('create_public_instrument');
    return result as String;
  }

  /// La primera versió (`version_number = 1`) creada per `create_public_instrument`.
  Future<PublicInstrumentVersion> fetchDraftVersion(String instrumentId) async {
    final row = await client
        .from('public_instrument_versions')
        .select()
        .eq('instrument_id', instrumentId)
        .eq('status', 'draft')
        .order('version_number', ascending: false)
        .limit(1)
        .single();
    return PublicInstrumentVersion.fromRow(row);
  }

  Future<void> saveDraft(String versionId, PublicInstrumentVersion draft) async {
    await client.from('public_instrument_versions').update(draft.toRow()).eq('id', versionId);
  }

  /// Totes les variants d'idioma d'"el mateix" instrument (mateix
  /// `translation_group_id`) -- inclou l'actual. Sense sessió: nomes es
  /// veuen les que ja tenen versió publicada, mateix criteri de
  /// `fetchPublished`.
  Future<List<PublicInstrument>> fetchTranslations(String translationGroupId) async {
    final rows = await client
        .from('public_instruments')
        .select('*, published_version:public_instrument_versions!published_version_id(*)')
        .eq('translation_group_id', translationGroupId)
        .not('published_version_id', 'is', null);
    return (rows as List).map((r) => PublicInstrument.fromRow((r as Map).cast<String, dynamic>())).toList();
  }

  /// Proposa una traducció a `locale` a partir de la versió PUBLICADA de
  /// `sourceInstrumentId` -- mai traducció automàtica
  /// (`propose_instrument_translation`, schema_v50). Retorna l'id de
  /// l'instrument nou.
  Future<String> proposeTranslation(String sourceInstrumentId, String locale) async {
    final result = await client.rpc('propose_instrument_translation', params: {
      'p_source_instrument_id': sourceInstrumentId,
      'p_locale': locale,
    });
    return result as String;
  }

  /// La ruta és `{user_id}/{fitxer}`, no cal `workspace_id` perquè la
  /// Biblioteca Pública és ortogonal al model d'organitzacions.
  Future<String> uploadPhoto({required String userId, required XFile file}) async {
    final ext = _extensionOf(file.name);
    final fileName = '${DateTime.now().microsecondsSinceEpoch}.$ext';
    final path = '$userId/$fileName';
    final bytes = stripExif(await file.readAsBytes());
    await client.storage.from(_bucket).uploadBinary(path, bytes, fileOptions: const FileOptions(upsert: true));
    return path;
  }

  /// Bucket privat des de schema_v66_photo_moderation_hardening.sql (abans
  /// era públic des de l'instant de pujar l'arxiu, abans fins i tot de cap
  /// revisió) -- URL firmada de vida curta, nomes es resol si la RLS deixa
  /// llegir aquesta fila (status = 'published', autor propi, o revisor). Un
  /// convidat sense sessió pot seguir obtenir la URL d'una foto ja
  /// publicada: la policy no exigeix auth.uid() per a status = 'published'.
  Future<String> photoUrl(String photoPath) => client.storage.from(_bucket).createSignedUrl(photoPath, 3600);

  /// Igual que [photoUrl] pero para varias fotos a la vez en una sola
  /// petición -- usado por `PublicLibraryScreen` para resolver todas las
  /// miniaturas de la lista de golpe. Rutas que fallan simplemente no
  /// aparecen en el mapa resultante.
  Future<Map<String, String>> photoUrls(List<String> photoPaths) async {
    if (photoPaths.isEmpty) return {};
    final results = await client.storage.from(_bucket).createSignedUrlsResult(photoPaths, 3600);
    final urls = <String, String>{};
    for (final r in results) {
      if (r is SignedUrlSuccess) urls[r.path] = r.signedUrl;
    }
    return urls;
  }

  String _extensionOf(String path) {
    final dot = path.lastIndexOf('.');
    if (dot == -1 || dot == path.length - 1) return 'jpg';
    return path.substring(dot + 1).toLowerCase();
  }
}
