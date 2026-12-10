import '../../core/observability/app_logger.dart';

/// گریڈ بینڈ — ایک ہی ذریعہ (REG-P2-023)
///
/// Grade bands: THE single source of truth for "percentage → grade",
/// read by BOTH the app models ([SubjectResult.grade] /
/// [StudentResult.grade] in `result.dart`) and the reporting engine
/// ([gradeFor] in `lib/core/reports/data/report_models.dart`).
///
/// Before this file the two readers each carried their own copy of the
/// scale — Urdu labels (الف+ … فیل) in `result.dart` and Latin labels
/// (A+ … F) in `report_models.dart` — with the same thresholds but
/// different labels, so the same percentage graded differently
/// depending on where it was shown.
///
/// Server side, the per-tenant override lives in
/// `public.tenant_settings.grade_bands` (migration 058): a JSONB array
/// of `{"min": <number 0..100>, "label": "<text>"}` bands, strictly
/// decreasing by `min`, enforced by a CHECK. NULL means "use the
/// product default below". Tenant admins edit it through the existing
/// `tenant_settings` RLS (member read / tenant-admin write, 004).
///
/// The product default is the Urdu scale the app already showed:
/// 90 الف+ · 80 الف · 70 ب · 60 ج · 50 د · 0 فیل. The trailing
/// `min: 0` band is the fallback, so every percentage maps to a band.

/// One band: percentages >= [min] earn [label]. Bands are matched in
/// order, first match wins, so [GradeBands] requires strictly
/// decreasing `min` values.
class GradeBand {
  final double min;
  final String label;

  const GradeBand({required this.min, required this.label});

  factory GradeBand.fromJson(Map<String, dynamic> json) {
    final rawMin = json['min'];
    final rawLabel = json['label'];
    if (rawMin is! num || !rawMin.isFinite) {
      throw const FormatException('GradeBand min must be a finite number');
    }
    if (rawLabel is! String || rawLabel.trim().isEmpty) {
      throw const FormatException('GradeBand label must be non-empty text');
    }
    return GradeBand(min: rawMin.toDouble(), label: rawLabel.trim());
  }

  Map<String, dynamic> toJson() => {'min': min, 'label': label};
}

/// An ordered grade scale: first band whose `min` is <= the percentage
/// wins. The last band is the fallback for everything below its `min`
/// (the default scale ends at `min: 0`, so it always matches).
class GradeBands {
  final List<GradeBand> bands;

  GradeBands(List<GradeBand> bands) : bands = List.unmodifiable(bands) {
    _validate(this.bands);
  }

  static void _validate(List<GradeBand> bands) {
    if (bands.isEmpty || bands.length > 12) {
      throw const FormatException('GradeBands needs 1..12 bands');
    }
    for (var i = 0; i < bands.length; i++) {
      final b = bands[i];
      if (!b.min.isFinite || b.min < 0 || b.min > 100) {
        throw const FormatException('GradeBand min must be 0..100');
      }
      if (b.label.isEmpty || b.label.length > 20) {
        throw const FormatException('GradeBand label must be 1..20 chars');
      }
      if (i > 0 && b.min >= bands[i - 1].min) {
        throw const FormatException('GradeBand mins must strictly decrease');
      }
    }
  }

  /// Product default (Urdu scale): the scale the app showed before
  /// migration 058, now shared by the app and reports.
  static const GradeBands defaults = GradeBands._const([
    GradeBand(min: 90, label: 'الف+'),
    GradeBand(min: 80, label: 'الف'),
    GradeBand(min: 70, label: 'ب'),
    GradeBand(min: 60, label: 'ج'),
    GradeBand(min: 50, label: 'د'),
    GradeBand(min: 0, label: 'فیل'),
  ]);

  // Const constructor for [defaults] only; validates at compile time
  // by construction (the literal above satisfies every rule).
  const GradeBands._const(this.bands);

  /// Parses the `tenant_settings.grade_bands` JSONB value (decoded by
  /// the Supabase client into a JSON list). Throws [FormatException]
  /// on any malformed shape — callers that must not fail use [tryParse].
  factory GradeBands.fromJson(dynamic json) {
    if (json is! List) {
      throw const FormatException('grade_bands must be a JSON array');
    }
    return GradeBands([
      for (final el in json)
        GradeBand.fromJson(
          el is Map
              ? Map<String, dynamic>.from(el)
              : throw const FormatException(
                  'grade_bands entries must be objects'),
        ),
    ]);
  }

  /// Lenient parse: `null` (or any malformed value) → `null`, so
  /// callers fall back to [defaults]. A stored value that fails the
  /// server CHECK can never reach us, but a stale client must never
  /// crash grading — it degrades to the default scale.
  static GradeBands? tryParse(dynamic json) {
    if (json == null) return null;
    try {
      return GradeBands.fromJson(json);
    } catch (e) {
      AppLogger().warning('GradeBands.tryParse failed', error: e);
      return null;
    }
  }

  List<Map<String, dynamic>> toJson() => [for (final b in bands) b.toJson()];

  /// Grade for [percentage]; `null` (nothing to divide by) renders
  /// as '—', matching the reporting engine's empty-state convention.
  String gradeFor(double? percentage) {
    if (percentage == null) return '—';
    for (final b in bands) {
      if (percentage >= b.min) return b.label;
    }
    return bands.last.label;
  }
}
