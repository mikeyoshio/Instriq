import 'dart:io';

import 'package:supabase_flutter/supabase_flutter.dart';

import '../models/catalog_community_photo.dart';
import '../utils/strip_exif.dart';

/// Fotos aportadas por la comunidad para instrumentos del catálogo global sin
/// foto verificada. Ver supabase/schema_v16_community_photos.sql +
/// schema_v66_photo_moderation_hardening.sql: la tabla modera antes de
/// publicar, y desde schema_v66 el bucket de Storage también es PRIVADO
/// (antes era público desde el instante de subir el archivo, antes incluso
/// de revisarlo) — por eso aquí se usa [getPhotoUrl] (createSignedUrl), que
/// solo funciona si la RLS de storage.objects deja leer esa fila concreta
/// (aprobada, propia, o admin). Un invitado sin sesión puede seguir
/// obteniendo la URL firmada de una foto ya aprobada: la policy no exige
/// auth.uid(), solo status = 'approved'.
class CatalogCommunityPhotoService {
  CatalogCommunityPhotoService._();
  static final CatalogCommunityPhotoService instance = CatalogCommunityPhotoService._();

  SupabaseClient get _client => Supabase.instance.client;

  static const _bucket = 'catalog-community-photos';

  /// Ruta de la foto aprobada por instrumento de catálogo — una única
  /// consulta para pintar el badge "sin foto" y la miniatura en
  /// CatalogScreen sin hacer una petición por instrumento. Si un instrumento
  /// tiene más de una foto aprobada (envíos sucesivos), se queda con la más
  /// reciente (mismo criterio que [fetchApprovedPhoto]).
  Future<Map<String, String>> fetchApprovedPhotoPaths(String refType) async {
    final rows = await _client
        .from('catalog_community_photos')
        .select('instrument_ref_id, photo_path')
        .eq('instrument_ref_type', refType)
        .eq('status', 'approved')
        .order('reviewed_at');
    final result = <String, String>{};
    for (final r in rows as List<dynamic>) {
      final row = r as Map<String, dynamic>;
      result[row['instrument_ref_id'] as String] = row['photo_path'] as String;
    }
    return result;
  }

  /// La foto aprobada más reciente para un instrumento concreto (puede haber
  /// varias enviadas a lo largo del tiempo; solo interesa la última
  /// aprobada), o null si no hay ninguna.
  Future<CatalogCommunityPhoto?> fetchApprovedPhoto(String refType, String refId) async {
    final row = await _client
        .from('catalog_community_photos')
        .select()
        .eq('instrument_ref_type', refType)
        .eq('instrument_ref_id', refId)
        .eq('status', 'approved')
        .order('reviewed_at', ascending: false)
        .limit(1)
        .maybeSingle();
    if (row == null) return null;
    return CatalogCommunityPhoto.fromRow(row);
  }

  /// La foto pendiente (si existe) que YA subió el usuario actual para este
  /// instrumento — para no dejarle enviar una segunda mientras la primera
  /// sigue en revisión.
  Future<CatalogCommunityPhoto?> fetchOwnPendingPhoto(String refType, String refId) async {
    final userId = _client.auth.currentUser?.id;
    if (userId == null) return null;
    final row = await _client
        .from('catalog_community_photos')
        .select()
        .eq('instrument_ref_type', refType)
        .eq('instrument_ref_id', refId)
        .eq('submitted_by', userId)
        .eq('status', 'pending')
        .maybeSingle();
    if (row == null) return null;
    return CatalogCommunityPhoto.fromRow(row);
  }

  /// Lista global de fotos pendientes para el panel de moderación (solo
  /// legible por admins, ver RLS).
  Future<List<CatalogCommunityPhoto>> fetchPendingForAdmin() async {
    final rows = await _client
        .from('catalog_community_photos')
        .select()
        .eq('status', 'pending')
        .order('created_at');
    return (rows as List<dynamic>).map((r) => CatalogCommunityPhoto.fromRow(r as Map<String, dynamic>)).toList();
  }

  /// Sube la foto al bucket público y crea la fila en estado 'pending'.
  /// [consentAccepted] debe venir ya confirmado por la UI (checkbox
  /// explícito) — el insert se rechaza por RLS si no es true.
  Future<CatalogCommunityPhoto> submitPhoto({
    required String refType,
    required String refId,
    required File file,
    required bool consentAccepted,
  }) async {
    final userId = _client.auth.currentUser?.id;
    if (userId == null) {
      throw StateError('Cal haver iniciat sessió per pujar una foto.');
    }
    if (!consentAccepted) {
      throw StateError('Cal acceptar l\'avís abans de pujar la foto.');
    }
    final ext = _extensionOf(file.path);
    final path = '$refType/$refId/${DateTime.now().microsecondsSinceEpoch}.$ext';
    await _client.storage.from(_bucket).uploadBinary(path, stripExif(await file.readAsBytes()));
    final row = await _client
        .from('catalog_community_photos')
        .insert({
          'instrument_ref_type': refType,
          'instrument_ref_id': refId,
          'photo_path': path,
          'submitted_by': userId,
          'consent_accepted': consentAccepted,
        })
        .select()
        .single();
    return CatalogCommunityPhoto.fromRow(row);
  }

  /// Aprueba o rechaza una foto pendiente (solo admins, vía RPC security
  /// definer). Al aprobar, si no se indica [creditName], el servidor usa el
  /// display_name del perfil de quien la subió. Al rechazar -- estado
  /// terminal, sin flujo de revisión como en public_instrument_versions --
  /// el archivo también se borra de Storage de verdad, no solo la fila:
  /// antes de schema_v66 un "rechazo" solo cambiaba una columna y el archivo
  /// se quedaba accesible para siempre en el bucket público.
  Future<CatalogCommunityPhoto> reviewPhoto({
    required String photoId,
    required bool approve,
    String? creditName,
    String? rejectionReason,
  }) async {
    final row = await _client.rpc('review_community_photo', params: {
      'p_photo_id': photoId,
      'p_approve': approve,
      'p_credit_name': creditName,
      'p_rejection_reason': rejectionReason,
    });
    final reviewed = CatalogCommunityPhoto.fromRow(row as Map<String, dynamic>);
    if (!approve) {
      try {
        await _client.storage.from(_bucket).remove([reviewed.photoPath]);
      } catch (_) {
        // El estado ya quedó en 'rejected' aunque falle el borrado del
        // archivo (p.ej. sin conexión); no bloquea la moderación en sí.
      }
    }
    return reviewed;
  }

  /// URL firmada de vida corta (el bucket es privado, ver comentario de
  /// clase) -- se resuelve cada vez que se necesita mostrar, no se guarda.
  Future<String> getPhotoUrl(String photoPath) {
    return _client.storage.from(_bucket).createSignedUrl(photoPath, 3600);
  }

  /// Igual que [getPhotoUrl] pero para varias fotos a la vez en una sola
  /// petición -- usado por `CatalogScreen` para resolver todas las
  /// miniaturas de comunidad visibles de golpe, en vez de una firma por
  /// instrumento. Rutas que fallan (p.ej. borradas) simplemente no aparecen
  /// en el mapa resultante.
  Future<Map<String, String>> getPhotoUrls(List<String> photoPaths) async {
    if (photoPaths.isEmpty) return {};
    final results = await _client.storage.from(_bucket).createSignedUrlsResult(photoPaths, 3600);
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
