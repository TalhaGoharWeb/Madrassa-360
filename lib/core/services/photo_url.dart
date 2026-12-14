/// طالب علم / عملے کی تصویر — نجی بکٹ، دستخط شدہ لنک
/// Student/staff photos live in PRIVATE storage buckets
/// (`student-photos` / `staff-photos`), so `photo_url` stores a
/// storage PATH (`<tenant>/students/<id>.<ext>`), never a public
/// URL — a public URL into a private bucket renders as a broken
/// image (sweep W2 #4). Display resolves the path to a short-lived
/// signed URL through [resolvePhotoUrl] / [PrivatePhotoAvatar].
///
/// Backward compatibility: rows written by older builds hold the
/// (broken) public URL of the private bucket; [classifyPhotoRef]
/// recognises that shape and extracts the path, so those photos
/// display again without a data migration. Any other http(s) URL
/// (external host, already-signed URL) is rendered as-is.
library;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';

import '../observability/app_logger.dart';
import 'supabase_service.dart';

/// Which private photo bucket a reference belongs to.
enum PhotoKind {
  student('student-photos', 'students'),
  staff('staff-photos', 'staff');

  const PhotoKind(this.bucket, this.folder);

  /// Storage bucket name.
  final String bucket;

  /// Folder segment inside the bucket (`<tenant>/<folder>/<id>.<ext>`),
  /// matching the upload-image Edge Function's layout.
  final String folder;
}

/// Canonical storage path for a photo. Pure.
String photoStoragePath(
  PhotoKind kind, {
  required String tenantId,
  required String entityId,
  required String extension,
}) {
  final ext = extension.trim().toLowerCase().replaceFirst('.', '');
  return '$tenantId/${kind.folder}/$entityId.${ext.isEmpty ? 'jpg' : ext}';
}

/// What a stored `photo_url` value actually is.
sealed class PhotoRef {
  const PhotoRef();
}

/// No photo.
class PhotoRefNone extends PhotoRef {
  const PhotoRefNone();
}

/// A directly renderable http(s) URL (external or already signed).
class PhotoRefUrl extends PhotoRef {
  const PhotoRefUrl(this.url);
  final String url;
}

/// A storage path inside [PhotoKind.bucket] — needs a signed URL.
class PhotoRefPath extends PhotoRef {
  const PhotoRefPath(this.path);
  final String path;
}

/// Classify a stored `photo_url` for [kind]. Pure.
///
/// * null/empty → [PhotoRefNone]
/// * legacy public URL of THIS private bucket
///   (`.../storage/v1/object/public/<bucket>/<path>`) → the path
///   (the URL itself 404s/403s against a private bucket)
/// * any other http(s) URL → [PhotoRefUrl] as-is
/// * anything else → [PhotoRefPath], with a leading `<bucket>/`
///   or `/` stripped if present
PhotoRef classifyPhotoRef(String? stored, PhotoKind kind) {
  final value = stored?.trim() ?? '';
  if (value.isEmpty) return const PhotoRefNone();
  final lower = value.toLowerCase();
  if (lower.startsWith('http://') || lower.startsWith('https://')) {
    final marker = '/storage/v1/object/public/${kind.bucket}/';
    final at = lower.indexOf(marker);
    if (at >= 0) {
      final path = value.substring(at + marker.length).split('?').first;
      if (path.isNotEmpty) return PhotoRefPath(Uri.decodeFull(path));
    }
    return PhotoRefUrl(value);
  }
  var path = value;
  if (path.startsWith('/')) path = path.substring(1);
  final bucketPrefix = '${kind.bucket}/';
  if (path.startsWith(bucketPrefix)) {
    path = path.substring(bucketPrefix.length);
  }
  return path.isEmpty ? const PhotoRefNone() : PhotoRefPath(path);
}

/// Signs a storage path. Injectable for tests.
typedef PhotoSigner = Future<String> Function(String bucket, String path);

Future<String> _supabaseSigner(String bucket, String path) =>
    SupabaseService.client.storage.from(bucket).createSignedUrl(path, 3600);

/// Signed URLs are valid 1 hour; cache for 50 minutes so list
/// scrolling does not re-sign per row, and refresh before expiry.
const Duration _signedCacheTtl = Duration(minutes: 50);
final Map<String, (String, DateTime)> _signedCache = {};

/// Resolve a stored `photo_url` to a renderable URL, or null when
/// there is no photo / signing failed (callers show the fallback
/// avatar — never a broken-image glyph).
Future<String?> resolvePhotoUrl(
  String? stored,
  PhotoKind kind, {
  PhotoSigner? signer,
  DateTime? now,
}) async {
  switch (classifyPhotoRef(stored, kind)) {
    case PhotoRefNone():
      return null;
    case PhotoRefUrl(:final url):
      return url;
    case PhotoRefPath(:final path):
      final at = now ?? DateTime.now();
      final key = '${kind.bucket}/$path';
      final cached = _signedCache[key];
      if (cached != null && at.difference(cached.$2) < _signedCacheTtl) {
        return cached.$1;
      }
      try {
        final url = await (signer ?? _supabaseSigner)(kind.bucket, path);
        if (url.isEmpty) return null;
        _signedCache[key] = (url, at);
        return url;
      } catch (e) {
        // Offline / RLS / object not uploaded yet: fallback avatar.
        AppLogger().warning('resolvePhotoUrl signing failed', error: e);
        return null;
      }
  }
}

/// Test seam: drop the signed-URL cache.
@visibleForTesting
void clearPhotoUrlCache() => _signedCache.clear();

/// Circle avatar that resolves a private-bucket photo reference to
/// a signed URL before rendering. Shows [fallback] while resolving,
/// when there is no photo, and if the image fails to load.
class PrivatePhotoAvatar extends StatefulWidget {
  const PrivatePhotoAvatar({
    super.key,
    required this.photoRef,
    required this.kind,
    required this.radius,
    required this.backgroundColor,
    required this.fallback,
    this.maxSize = 128,
  });

  /// Stored `photo_url` value (path, legacy public URL, or URL).
  final String? photoRef;
  final PhotoKind kind;
  final double radius;
  final Color backgroundColor;

  /// Shown when no photo can be rendered (letter/icon).
  final Widget fallback;

  /// Decode bound passed to the cached image provider.
  final int maxSize;

  @override
  State<PrivatePhotoAvatar> createState() => _PrivatePhotoAvatarState();
}

class _PrivatePhotoAvatarState extends State<PrivatePhotoAvatar> {
  Future<String?>? _future;
  bool _loadFailed = false;

  @override
  void initState() {
    super.initState();
    _resolve();
  }

  @override
  void didUpdateWidget(PrivatePhotoAvatar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.photoRef != widget.photoRef ||
        oldWidget.kind != widget.kind) {
      _loadFailed = false;
      _resolve();
    }
  }

  void _resolve() {
    _future = resolvePhotoUrl(widget.photoRef, widget.kind);
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<String?>(
      future: _future,
      builder: (context, snapshot) {
        final url = snapshot.data;
        final showPhoto = url != null && url.isNotEmpty && !_loadFailed;
        return CircleAvatar(
          radius: widget.radius,
          backgroundColor: widget.backgroundColor,
          backgroundImage: showPhoto
              ? CachedNetworkImageProvider(url,
                  maxWidth: widget.maxSize, maxHeight: widget.maxSize)
              : null,
          onBackgroundImageError: showPhoto
              ? (_, __) {
                  if (mounted) setState(() => _loadFailed = true);
                }
              : null,
          child: showPhoto ? null : widget.fallback,
        );
      },
    );
  }
}
