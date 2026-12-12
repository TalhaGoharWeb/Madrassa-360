/// Phase 11 — colour corrections + meta-line joining (unit).
///
/// Light-mode status text measured below WCAG AA on white/mint
/// (success 2.78:1, warning 2.16:1, info 3.12:1, leave 1.63:1,
/// accent 2.45:1, gold 2.42:1). The resolver now maps those tokens
/// to same-hue dark variants in light mode, mirroring the phase-10
/// dark-bright mapping. Also pins: light outline visibility,
/// disabled-button pair, badge/chip darkened foregrounds keeping
/// their hue, and joinMeta omitting missing parts so tile meta
/// lines never lead with a dangling dash/bullet.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:madrasa_360/core/constants/app_colors.dart';
import 'package:madrasa_360/core/utils/meta_join.dart';
import 'package:madrasa_360/data/models/fee.dart';

void main() {
  group('joinMeta — no dangling separators', () {
    test('joins present parts with a bullet', () {
      expect(joinMeta(['احمد علی', 'نقد']), 'احمد علی • نقد');
      expect(joinMeta(['درجہ اول', 'ستمبر 2026']), 'درجہ اول • ستمبر 2026');
    });

    test('omits null, empty and dash-placeholder parts', () {
      // The screenshot defects: «— • نقد», «- ستمبر 2026»,
      // «• 3 ماہ بقایا» must never render.
      expect(joinMeta(['—', 'نقد']), 'نقد');
      expect(joinMeta(['', 'ستمبر 2026']), 'ستمبر 2026');
      expect(joinMeta([null, '3 ماہ بقایا']), '3 ماہ بقایا');
      expect(joinMeta(['طالب علم', '']), 'طالب علم');
      expect(joinMeta([null, '', '—']), '');
    });

    test('trims parts', () {
      expect(joinMeta([' احمد ', ' نقد ']), 'احمد • نقد');
    });
  });

  group('light resolver — status tokens pass AA on white and mint', () {
    const tokens = <String, Color>{
      'success': AppColors.success,
      'present': AppColors.present,
      'paid': AppColors.paid,
      'warning': AppColors.warning,
      'pending': AppColors.pending,
      'info': AppColors.info,
      'late': AppColors.late,
      'leave': AppColors.leave,
      'accent': AppColors.accent,
      'gold': AppColors.gold,
      'primary': AppColors.primary,
      'error': AppColors.error,
      'accentDark': AppColors.accentDark,
      'textSecondary': AppColors.textSecondary,
    };

    test('every resolved light foreground is ≥4.5:1', () {
      for (final entry in tokens.entries) {
        final resolved = AppColors.foreground(entry.value, Brightness.light);
        for (final bg in [AppColors.surface, AppColors.background]) {
          expect(
            AppColors.contrastRatio(resolved, bg),
            greaterThanOrEqualTo(4.5),
            reason: '${entry.key} resolved on $bg',
          );
        }
      }
    });

    test('dark variants are same-hue, not black/grey', () {
      expect(AppColors.foreground(AppColors.success, Brightness.light),
          AppColors.successDark);
      expect(AppColors.foreground(AppColors.warning, Brightness.light),
          AppColors.warningDark);
      expect(AppColors.foreground(AppColors.info, Brightness.light),
          AppColors.infoDark);
      expect(AppColors.foreground(AppColors.leave, Brightness.light),
          AppColors.leaveDark);
      expect(AppColors.foreground(AppColors.accent, Brightness.light),
          AppColors.accentDark);
      expect(AppColors.foreground(AppColors.gold, Brightness.light),
          AppColors.goldDark);
    });
  });

  group('boundaries and disabled state', () {
    test('light outline is a visible boundary (≥3:1), divider is not', () {
      expect(
        AppColors.contrastRatio(AppColors.lightOutline, AppColors.surface),
        greaterThanOrEqualTo(3.0),
      );
      expect(
        AppColors.contrastRatio(AppColors.lightOutline, AppColors.background),
        greaterThanOrEqualTo(3.0),
      );
      expect(
        AppColors.contrastRatio(AppColors.divider, AppColors.surface),
        lessThan(3.0),
      );
    });

    test('disabled button label is readable in both modes', () {
      // Light: textSecondary on grey200. Dark: darkNavUnselected on
      // darkDivider. (Was white on divider — 1.88:1 in light.)
      expect(
        AppColors.contrastRatio(AppColors.textSecondary, AppColors.grey200),
        greaterThanOrEqualTo(4.5),
      );
      expect(
        AppColors.contrastRatio(
            AppColors.darkNavUnselected, AppColors.darkDivider),
        greaterThanOrEqualTo(3.0),
      );
    });
  });

  group('Fee.fromJson — students→classes embed', () {
    test('parses student name and class from the joined row', () {
      final fee = Fee.fromJson({
        'id': 'f1',
        'tenant_id': 't1',
        'student_id': 's1',
        'month': '2026-09',
        'amount_due': 500,
        'amount_paid': 500,
        'due_date': '2026-09-10',
        'status': 'paid',
        'students': {
          'name': 'احمد علی',
          'roll_no': '101',
          'classes': {'name': 'جماعت اول'},
        },
      });
      expect(fee.studentName, 'احمد علی');
      expect(fee.studentClass, 'جماعت اول');
    });

    test('missing join yields empty strings (tile falls back honestly)', () {
      final fee = Fee.fromJson({
        'id': 'f1',
        'tenant_id': 't1',
        'student_id': 's1',
        'month': '2026-09',
        'amount_due': 500,
        'amount_paid': 0,
        'due_date': '2026-09-10',
        'status': 'pending',
        'students': null,
      });
      expect(fee.studentName, '');
      expect(fee.studentClass, '');
    });
  });
}
