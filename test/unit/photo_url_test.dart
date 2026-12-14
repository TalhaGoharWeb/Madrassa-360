// Sweep W2 #4: private-bucket photo path/URL resolution.
// photo_url stores a storage PATH; display signs it. Legacy rows
// hold the broken public URL of the private bucket and must heal
// by path extraction; other http URLs render as-is.

import 'package:flutter_test/flutter_test.dart';
import 'package:madrasa_360/core/services/photo_url.dart';

void main() {
  setUp(clearPhotoUrlCache);

  group('photoStoragePath', () {
    test('canonical tenant/folder/id.ext layout', () {
      expect(
        photoStoragePath(PhotoKind.student,
            tenantId: 't1', entityId: 's1', extension: 'JPG'),
        't1/students/s1.jpg',
      );
      expect(
        photoStoragePath(PhotoKind.staff,
            tenantId: 't1', entityId: 'u1', extension: '.webp'),
        't1/staff/u1.webp',
      );
      expect(
        photoStoragePath(PhotoKind.student,
            tenantId: 't1', entityId: 's1', extension: ''),
        't1/students/s1.jpg',
      );
    });
  });

  group('classifyPhotoRef', () {
    test('null/empty is none', () {
      expect(classifyPhotoRef(null, PhotoKind.student), isA<PhotoRefNone>());
      expect(classifyPhotoRef('  ', PhotoKind.student), isA<PhotoRefNone>());
    });

    test('storage path stays a path', () {
      final ref = classifyPhotoRef('t1/students/s1.jpg', PhotoKind.student);
      expect(ref, isA<PhotoRefPath>());
      expect((ref as PhotoRefPath).path, 't1/students/s1.jpg');
    });

    test('bucket-prefixed path strips the bucket', () {
      final ref = classifyPhotoRef(
          'student-photos/t1/students/s1.jpg', PhotoKind.student);
      expect((ref as PhotoRefPath).path, 't1/students/s1.jpg');
    });

    test('legacy public URL of the private bucket heals to its path', () {
      final ref = classifyPhotoRef(
        'https://xyz.supabase.co/storage/v1/object/public/'
        'student-photos/t1/students/s1.jpg',
        PhotoKind.student,
      );
      expect(ref, isA<PhotoRefPath>());
      expect((ref as PhotoRefPath).path, 't1/students/s1.jpg');
    });

    test('legacy public URL of the OTHER bucket is not claimed', () {
      const url = 'https://xyz.supabase.co/storage/v1/object/public/'
          'staff-photos/t1/staff/u1.jpg';
      final ref = classifyPhotoRef(url, PhotoKind.student);
      expect(ref, isA<PhotoRefUrl>());
      expect((ref as PhotoRefUrl).url, url);
    });

    test('external and already-signed URLs render as-is', () {
      const ext = 'https://example.com/photo.jpg';
      expect(
          (classifyPhotoRef(ext, PhotoKind.student) as PhotoRefUrl).url, ext);
      const signed = 'https://xyz.supabase.co/storage/v1/object/sign/'
          'student-photos/t1/students/s1.jpg?token=abc';
      expect((classifyPhotoRef(signed, PhotoKind.student) as PhotoRefUrl).url,
          signed);
    });
  });

  group('resolvePhotoUrl', () {
    test('path signs through the signer and caches', () async {
      var calls = 0;
      Future<String> signer(String bucket, String path) async {
        calls++;
        return 'https://signed/$bucket/$path?token=$calls';
      }

      final first = await resolvePhotoUrl(
          't1/students/s1.jpg', PhotoKind.student,
          signer: signer);
      final second = await resolvePhotoUrl(
          't1/students/s1.jpg', PhotoKind.student,
          signer: signer);
      expect(first, 'https://signed/student-photos/t1/students/s1.jpg?token=1');
      expect(second, first);
      expect(calls, 1, reason: 'signed URL cached within TTL');
    });

    test('legacy public URL resolves via signing its path', () async {
      final url = await resolvePhotoUrl(
        'https://xyz.supabase.co/storage/v1/object/public/'
        'staff-photos/t1/staff/u1.png',
        PhotoKind.staff,
        signer: (bucket, path) async => 'signed://$bucket/$path',
      );
      expect(url, 'signed://staff-photos/t1/staff/u1.png');
    });

    test('http URL passes through without signing', () async {
      final url = await resolvePhotoUrl(
        'https://example.com/p.jpg',
        PhotoKind.student,
        signer: (bucket, path) async => throw StateError('must not sign'),
      );
      expect(url, 'https://example.com/p.jpg');
    });

    test('signing failure resolves null (fallback avatar)', () async {
      final url = await resolvePhotoUrl(
        't1/students/s1.jpg',
        PhotoKind.student,
        signer: (bucket, path) async => throw StateError('offline'),
      );
      expect(url, isNull);
    });

    test('no photo resolves null', () async {
      expect(await resolvePhotoUrl(null, PhotoKind.student), isNull);
      expect(await resolvePhotoUrl('', PhotoKind.staff), isNull);
    });
  });
}
