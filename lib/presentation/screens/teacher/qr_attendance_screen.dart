/// QR حاضری — Phase 15e.
///
/// Scan student ID-card QR codes to mark present in the selected
/// class/date/timing register. Saves go through the same
/// local-first attendance notifier as the roster screen (Drift +
/// sync queue), so scanning works offline.
///
/// Honest limits, stated in UI:
///   * Windows/Linux desktop has no camera scanner plugin — the
///     screen says so and offers manual code entry; the roster
///     remains the fallback everywhere.
///   * Web DOES scan: mobile_scanner 7.5.1 ships a web
///     implementation (getUserMedia + BarcodeDetector, falling
///     back to zxing-wasm). It needs a secure context (https or
///     localhost) and camera permission; when the camera cannot
///     open, the error state says so and manual entry remains.
///   * The QR checksum rejects foreign codes; it is not a
///     signature (see student_qr.dart).
library;

import 'dart:async';

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../../../core/constants/app_typography.dart';
import '../../../core/design/m360.dart';
import '../../../core/qr/student_qr.dart';
import '../../../core/services/tenant_context.dart';
import '../../../data/models/academic_calendar.dart';
import '../../../data/models/attendance_record.dart';
import '../../../data/models/attendance_status.dart';
import '../../../providers/attendance_provider.dart';
import '../../../providers/auth_provider.dart';
import '../../widgets/teacher_pin_gate.dart';

class QrAttendanceScreen extends ConsumerStatefulWidget {
  final String classId;
  final DateTime date;
  final AttendanceTiming? timing;
  final String classLabel;

  /// Test seam: scanned payloads injected instead of the camera.
  final Stream<String>? scanStream;

  /// Test seam / platform override for camera availability.
  final bool? cameraSupportedOverride;

  const QrAttendanceScreen({
    super.key,
    required this.classId,
    required this.date,
    this.timing,
    this.classLabel = '',
    this.scanStream,
    this.cameraSupportedOverride,
  });

  @override
  ConsumerState<QrAttendanceScreen> createState() => _QrAttendanceScreenState();
}

class _QrAttendanceScreenState extends ConsumerState<QrAttendanceScreen> {
  MobileScannerController? _controller;
  StreamSubscription<String>? _sub;
  final _manual = TextEditingController();

  /// Students marked present in this scanning session.
  final Set<String> _marked = {};
  final List<String> _markedNames = [];
  String? _message;
  bool _messageIsError = false;
  bool _busy = false;
  DateTime _lastScanAt = DateTime.fromMillisecondsSinceEpoch(0);
  String _lastRaw = '';

  bool get _cameraSupported =>
      widget.cameraSupportedOverride ??
      // kIsWeb first: defaultTargetPlatform reports the HOST OS in a
      // browser. mobile_scanner supports web (see library doc);
      // native gates unchanged (Android/iOS/macOS only).
      (kIsWeb ||
          defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS ||
          defaultTargetPlatform == TargetPlatform.macOS);

  AttendanceParams get _params => AttendanceParams(
        classId: widget.classId,
        date: widget.date,
        timing: widget.timing,
      );

  @override
  void initState() {
    super.initState();
    if (widget.scanStream != null) {
      _sub = widget.scanStream!.listen(_onCode);
    } else if (_cameraSupported) {
      _controller = MobileScannerController(
        formats: const [BarcodeFormat.qrCode],
        detectionSpeed: DetectionSpeed.noDuplicates,
      );
    }
  }

  @override
  void dispose() {
    _sub?.cancel();
    _controller?.dispose();
    _manual.dispose();
    super.dispose();
  }

  void _say(String msg, {bool error = false}) {
    if (!mounted) return;
    setState(() {
      _message = msg;
      _messageIsError = error;
    });
  }

  Future<void> _onCode(String raw) async {
    // Debounce the same card held in front of the camera.
    final now = DateTime.now();
    if (raw == _lastRaw &&
        now.difference(_lastScanAt) < const Duration(seconds: 2)) {
      return;
    }
    _lastRaw = raw;
    _lastScanAt = now;
    if (_busy) return;

    final payload = StudentQr.tryParse(raw);
    if (payload == null) {
      _say('یہ مدرسہ 360 کا طالب علم کارڈ نہیں ہے', error: true);
      return;
    }
    final tenantId = ref.read(currentTenantIdProvider);
    if (tenantId == null || payload.tenantId != tenantId) {
      _say('یہ کارڈ اس مدرسے کا نہیں ہے', error: true);
      return;
    }
    if (_marked.contains(payload.studentId)) {
      _say('اس طالب علم کی حاضری پہلے ہی لگ چکی ہے', error: true);
      return;
    }

    setState(() => _busy = true);
    try {
      final roster = await ref.read(classAttendanceProvider(_params).future);
      AttendanceRecord? record;
      for (final r in roster) {
        if (r.studentId == payload.studentId) record = r;
      }
      if (record == null) {
        _say('یہ طالب علم اس جماعت میں نہیں ہے', error: true);
        return;
      }
      if (record.id != null && record.status == AttendanceStatus.present) {
        _marked.add(record.studentId);
        _say('${record.studentName} — حاضری پہلے سے درج ہے');
        return;
      }
      final teacherId = ref.read(currentUserProvider)?.id;
      if (teacherId == null) {
        _say('لاگ ان درکار ہے', error: true);
        return;
      }
      // Same shared-phone PIN attribution as roster save (15c).
      if (!mounted) return;
      final gate = await ensureTeacherPin(context, ref);
      if (!gate.proceed || !mounted) return;
      await ref.read(attendanceRecordNotifierProvider.notifier).save([
        record.copyWith(
          status: AttendanceStatus.present,
          teacherId: gate.attribution?.userId ?? teacherId,
        ),
      ]);
      if (!mounted) return;
      if (ref.read(attendanceRecordNotifierProvider) is AsyncError) {
        _say('حاضری محفوظ نہیں ہو سکی — دوبارہ کوشش کریں', error: true);
        return;
      }
      _marked.add(record.studentId);
      _markedNames.insert(0, record.studentName);
      SystemSound.play(SystemSoundType.alert);
      HapticFeedback.mediumImpact();
      _say('${record.studentName} — حاضر درج ہو گیا');
    } catch (_) {
      _say('حاضری محفوظ نہیں ہو سکی — دوبارہ کوشش کریں', error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final roster = ref.watch(classAttendanceProvider(_params));
    return Scaffold(
      appBar: AppBar(title: const Text('QR حاضری')),
      body: ListView(
        padding: const EdgeInsets.all(M360Spacing.md),
        children: [
          Text(
            widget.classLabel.isEmpty
                ? 'طالب علم کے کارڈ کا QR کوڈ کیمرے کے سامنے رکھیں'
                : '${widget.classLabel} — کارڈ کا QR کوڈ کیمرے کے سامنے رکھیں',
          ),
          const SizedBox(height: M360Spacing.sm),
          if (_cameraSupported && _controller != null)
            ClipRRect(
              borderRadius: BorderRadius.circular(12),
              child: SizedBox(
                height: 280,
                child: MobileScanner(
                  controller: _controller,
                  onDetect: (capture) {
                    for (final b in capture.barcodes) {
                      final v = b.rawValue;
                      if (v != null && v.isNotEmpty) _onCode(v);
                    }
                  },
                  errorBuilder: (context, error) => Center(
                    child: Text(
                      kIsWeb
                          ? 'کیمرہ نہیں کھل سکا — براؤزر میں کیمرے کی اجازت '
                              'چیک کریں یا نیچے کوڈ لکھیں'
                          : 'کیمرہ نہیں کھل سکا — اجازت چیک کریں یا نیچے کوڈ لکھیں',
                      style: AppTypography.bodyMedium
                          .copyWith(color: Theme.of(context).colorScheme.error),
                    ),
                  ),
                ),
              ),
            )
          else
            Card(
              child: Padding(
                padding: const EdgeInsets.all(M360Spacing.md),
                child: Text(
                  _cameraSupported
                      ? 'کیمرہ تیار ہو رہا ہے…'
                      : 'اس کمپیوٹر پر کیمرہ اسکین دستیاب نہیں — '
                          'QR حاضری موبائل یا ویب براؤزر پر ہوگی۔ یہاں '
                          'کوڈ لکھ کر بھی حاضری لگ سکتی ہے، یا فہرست '
                          'سے لگائیں۔',
                ),
              ),
            ),
          const SizedBox(height: M360Spacing.md),
          Row(
            children: [
              Expanded(
                child: M360TextField(
                  controller: _manual,
                  label: 'کوڈ لکھیں (اختیاری)',
                  hint: 'M360QR1|…',
                  latinData: true,
                  autocorrect: false,
                  enableSuggestions: false,
                  textInputAction: TextInputAction.done,
                  onFieldSubmitted: (_) {
                    final v = _manual.text.trim();
                    if (v.isNotEmpty && !_busy) _onCode(v);
                  },
                ),
              ),
              const SizedBox(width: M360Spacing.sm),
              M360PrimaryButton(
                label: 'درج کریں',
                onPressed: _busy
                    ? null
                    : () {
                        final v = _manual.text.trim();
                        if (v.isNotEmpty) _onCode(v);
                      },
              ),
            ],
          ),
          if (_message != null) ...[
            const SizedBox(height: M360Spacing.md),
            Card(
              color: _messageIsError
                  ? Theme.of(context).colorScheme.errorContainer
                  : Theme.of(context).colorScheme.primaryContainer,
              child: Padding(
                padding: const EdgeInsets.all(M360Spacing.md),
                child: Row(
                  children: [
                    Icon(_messageIsError
                        ? Icons.error_outline
                        : Icons.check_circle_outline),
                    const SizedBox(width: M360Spacing.sm),
                    Expanded(child: Text(_message!)),
                  ],
                ),
              ),
            ),
          ],
          const SizedBox(height: M360Spacing.md),
          roster.when(
            data: (records) => Text(
              'اس نشست میں درج: ${_marked.length} از ${records.length}',
            ),
            loading: () => const Text('فہرست لوڈ ہو رہی ہے…'),
            error: (_, __) => const Text('فہرست لوڈ نہیں ہو سکی'),
          ),
          for (final name in _markedNames)
            ListTile(
              leading: const Icon(Icons.check_circle_outline),
              title: Text(name),
              subtitle: const Text('حاضر'),
              dense: true,
            ),
        ],
      ),
    );
  }
}
