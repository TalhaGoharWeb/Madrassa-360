/// میرا ڈیٹا — Phase 15e export screen.
///
/// Open-format exports of the madrasa's own data (XLSX / CSV /
/// JSON), saved wherever the admin chooses. Works offline from
/// the local database; scope limits are stated on screen.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../core/design/m360.dart';
import '../../../core/export/data_export.dart';
import '../../../core/services/tenant_context.dart';
import '../../../data/local/database_provider.dart';

/// Save seam (tests inject a fake; production uses the system
/// save dialog). Returns true when a file was actually saved.
typedef ExportSaver = Future<bool> Function(
    String fileName, Uint8List bytes, String mimeType);

Future<bool> _saveWithFilePicker(
    String fileName, Uint8List bytes, String mimeType) async {
  final uri = await FilePicker.saveFile(
    fileName: fileName,
    bytes: bytes,
    mimeType: mimeType,
  );
  return uri != null;
}

final exportSaverProvider = Provider<ExportSaver>((ref) => _saveWithFilePicker);

class MyDataScreen extends ConsumerStatefulWidget {
  const MyDataScreen({super.key});

  @override
  ConsumerState<MyDataScreen> createState() => _MyDataScreenState();
}

class _MyDataScreenState extends ConsumerState<MyDataScreen> {
  bool _busy = false;
  String? _lastExport;

  @override
  void initState() {
    super.initState();
    SharedPreferences.getInstance().then((p) {
      if (mounted) {
        setState(() => _lastExport = p.getString('my_data_last_export'));
      }
    });
  }

  String _stamp() {
    final n = DateTime.now();
    String two(int v) => v.toString().padLeft(2, '0');
    return '${n.year}${two(n.month)}${two(n.day)}';
  }

  Future<void> _run(
    String label,
    Future<({String name, Uint8List bytes, String mime})> Function(
            DataExport export)
        build,
  ) async {
    final tenantId = ref.read(currentTenantIdProvider);
    if (tenantId == null || _busy) return;
    setState(() => _busy = true);
    try {
      final export =
          DataExport(db: ref.read(appDatabaseProvider), tenantId: tenantId);
      final file = await build(export);
      final saved =
          await ref.read(exportSaverProvider)(file.name, file.bytes, file.mime);
      if (!mounted) return;
      if (saved) {
        final now = DateTime.now().toIso8601String().substring(0, 10);
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString('my_data_last_export', now);
        if (!mounted) return;
        setState(() => _lastExport = now);
        showM360SnackBar(context, '$label محفوظ ہو گیا');
      } else {
        showM360SnackBar(context, 'محفوظ کرنا منسوخ کر دیا گیا');
      }
    } catch (_) {
      if (mounted) {
        showM360SnackBar(context, '$label تیار نہیں ہو سکا — دوبارہ کوشش کریں',
            isError: true);
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('میرا ڈیٹا')),
      body: ListView(
        padding: const EdgeInsets.all(M360Spacing.md),
        children: [
          const Text(
            'مدرسے کا ڈیٹا آپ کا ہے۔ یہاں سے طلبہ، عملہ، فیس، حاضری اور '
            'نتائج کھلی صورت (Excel / CSV / JSON) میں نکال کر جہاں چاہیں '
            'محفوظ کریں — انٹرنیٹ کے بغیر بھی۔',
          ),
          const SizedBox(height: M360Spacing.sm),
          const Text(
            'نوٹ: یہ اس آلے میں موجود ڈیٹا ہے۔ حفظ، عطیات، تنخواہ اور '
            'نظام الاوقات جیسے حصے سرور پر ہوتے ہیں، اس فائل میں شامل نہیں۔ '
            'مکمل بحالی کے لیے «بیک اپ» والی فائل استعمال کریں۔',
          ),
          if (_lastExport != null) ...[
            const SizedBox(height: M360Spacing.sm),
            Text('آخری ایکسپورٹ: $_lastExport'),
          ],
          const SizedBox(height: M360Spacing.md),
          M360PrimaryButton(
            label: 'Excel فائل (تمام شیٹس)',
            icon: Icons.table_chart_outlined,
            fullWidth: true,
            onPressed: _busy
                ? null
                : () => _run(
                      'Excel فائل',
                      (e) async => (
                        name: 'madrassa360-data-${_stamp()}.xlsx',
                        bytes: await e.xlsxBundle(),
                        mime:
                            'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
                      ),
                    ),
          ),
          const SizedBox(height: M360Spacing.sm),
          M360SecondaryButton(
            label: 'CSV فائل',
            icon: Icons.description_outlined,
            fullWidth: true,
            onPressed: _busy
                ? null
                : () => _run(
                      'CSV فائل',
                      (e) async => (
                        name: 'madrassa360-data-${_stamp()}.csv',
                        bytes: Uint8List.fromList(
                            utf8.encode(await e.csvBundle())),
                        mime: 'text/csv',
                      ),
                    ),
          ),
          const SizedBox(height: M360Spacing.sm),
          M360SecondaryButton(
            label: 'JSON مکمل ڈیٹا',
            icon: Icons.data_object_outlined,
            fullWidth: true,
            onPressed: _busy
                ? null
                : () => _run(
                      'JSON فائل',
                      (e) async => (
                        name: 'madrassa360-data-${_stamp()}.json',
                        bytes: Uint8List.fromList(
                            utf8.encode(await e.jsonExport())),
                        mime: 'application/json',
                      ),
                    ),
          ),
          const SizedBox(height: M360Spacing.md),
          const Text(
            'Google Drive پر خودکار بیک اپ کے لیے مدرسے کو اپنا Google '
            'اکاؤنٹ جوڑنا ہوگا — یہ فیصلہ ابھی باقی ہے، اس لیے یہاں صرف '
            'دستی محفوظ کرنا دیا گیا ہے۔',
          ),
        ],
      ),
    );
  }
}
