/// Native tenant-logo cache under the app-support directory:
/// `Madrassa360/branding/<tenantId>/logo.png` — tenant-scoped so one tenant's logo can
/// never leak into another tenant's reports.
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// The tenant-scoped logo cache path. Single definition of the cache
/// location — writers and readers must use this, never a hard-coded
/// duplicate.
Future<String> tenantLogoCachePath(String tenantId) async {
  final support = await getApplicationSupportDirectory();
  return p.join(support.path, 'Madrassa360', 'branding', tenantId, 'logo.png');
}

Future<Uint8List?> readTenantLogoCache(String tenantId) async {
  final file = File(await tenantLogoCachePath(tenantId));
  if (!await file.exists()) return null;
  return file.readAsBytes();
}

Future<void> writeTenantLogoCache(String tenantId, List<int> bytes) async {
  final file = File(await tenantLogoCachePath(tenantId));
  await file.parent.create(recursive: true);
  await file.writeAsBytes(bytes, flush: true);
}

Future<void> clearTenantLogoCache(String tenantId) async {
  final file = File(await tenantLogoCachePath(tenantId));
  if (await file.exists()) await file.delete();
}
