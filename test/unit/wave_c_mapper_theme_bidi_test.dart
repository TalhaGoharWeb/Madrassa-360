/// Wave C regressions: shared module error mapper (CODE-M4), theme
/// gaps + branding merge (UI medium), bidi isolates (UI medium).
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:madrasa_360/core/design/m360_ltr.dart';
import 'package:madrasa_360/core/errors/module_error_mapper.dart';
import 'package:madrasa_360/core/theme/app_theme.dart';
import 'package:madrasa_360/core/utils/meta_join.dart';
import 'package:madrasa_360/providers/tenant_branding_provider.dart';

void main() {
  group('sharedModuleErrorUrdu (CODE-M4)', () {
    test('domain message wins over shared mapping', () {
      expect(
        sharedModuleErrorUrdu(
          Exception('overpayment: permission denied'),
          tag: 'test',
          domainMessages: const {'overpayment': 'رقم زیادہ ہے'},
        ),
        'رقم زیادہ ہے',
      );
    });

    test('permission / RLS / 42501 map to permission wording', () {
      for (final raw in [
        'permission denied for table fees',
        'new row violates row-level security policy',
        'PostgrestException(code: 42501)',
        'missing fees.collect',
      ]) {
        expect(
          sharedModuleErrorUrdu(Exception(raw), tag: 'test'),
          contains('اجازت'),
          reason: raw,
        );
      }
      expect(
        sharedModuleErrorUrdu(
          Exception('permission denied'),
          tag: 'test',
          permissionMessage: 'آپ کو فیس وصول کرنے کی اجازت نہیں',
        ),
        'آپ کو فیس وصول کرنے کی اجازت نہیں',
      );
    });

    test('foreign key and unique violations', () {
      expect(
        sharedModuleErrorUrdu(Exception('23503 fk violation'), tag: 't'),
        contains('استعمال ہو رہا ہے'),
      );
      expect(
        sharedModuleErrorUrdu(Exception('23505 duplicate key'), tag: 't'),
        contains('پہلے سے موجود'),
      );
    });

    test('network and fallback never leak raw exception text', () {
      expect(
        sharedModuleErrorUrdu(Exception('SocketException: failed'), tag: 't'),
        contains('انٹرنیٹ'),
      );
      final msg = sharedModuleErrorUrdu(
        Exception('secret internal detail xyz'),
        tag: 't',
      );
      expect(msg, isNot(contains('xyz')));
      expect(
        sharedModuleErrorUrdu(Exception('boom'),
            tag: 't', fallbackMessage: 'عطیہ درج نہیں ہو سکا'),
        'عطیہ درج نہیں ہو سکا',
      );
    });
  });

  group('theme gaps (UI medium)', () {
    for (final (name, theme) in [
      ('light', AppTheme.lightTheme),
      ('dark', AppTheme.darkTheme),
    ]) {
      test('$name theme defines dialog/sheet/popup/switch themes', () {
        expect(theme.dialogTheme.backgroundColor, isNotNull);
        expect(theme.dialogTheme.titleTextStyle?.fontFamily, isNotNull);
        expect(theme.bottomSheetTheme.backgroundColor, isNotNull);
        expect(theme.bottomSheetTheme.showDragHandle, isTrue);
        expect(theme.popupMenuTheme.color, isNotNull);
        expect(theme.popupMenuTheme.textStyle?.fontFamily, isNotNull);
        final selected =
            theme.switchTheme.trackColor?.resolve({WidgetState.selected});
        final unselected = theme.switchTheme.trackColor?.resolve({});
        expect(selected, isNotNull);
        expect(unselected, isNotNull);
        expect(selected, isNot(unselected));
      });
    }

    test('branding merges button theme instead of replacing it', () {
      const branding = TenantBranding(
        name: 'Test',
        primaryColor: Color(0xFF123456),
        secondaryColor: Color(0xFF234567),
        accentColor: Color(0xFF345678),
        fontFamily: 'NafeesNastaleeq',
        language: 'ur',
      );
      final base = AppTheme.lightTheme;
      final branded = base.withTenantBranding(branding);
      final style = branded.elevatedButtonTheme.style!;
      expect(style.backgroundColor?.resolve({}), const Color(0xFF123456));
      // Base padding/shape/text style survive (the wholesale-replace bug).
      expect(style.padding?.resolve({}),
          base.elevatedButtonTheme.style!.padding?.resolve({}));
      expect(style.shape?.resolve({}),
          base.elevatedButtonTheme.style!.shape?.resolve({}));
      expect(style.textStyle?.resolve({})?.fontFamily,
          base.elevatedButtonTheme.style!.textStyle?.resolve({})?.fontFamily);
    });
  });

  group('bidi isolates (UI medium)', () {
    test('isolateLatin wraps Latin/digit data, leaves Urdu alone', () {
      expect(isolateLatin('a@b.com'), '\u2066a@b.com\u2069');
      expect(isolateLatin('03001234567'), '\u206603001234567\u2069');
      expect(isolateLatin('احمد علی'), 'احمد علی');
      expect(isolateLatin(''), '');
    });

    test('joinMeta isolates pure-Latin parts only', () {
      expect(
          joinMeta(['احمد', '03001234567']), 'احمد • \u206603001234567\u2069');
      expect(joinMeta(['درجہ اول', 'ستمبر 2026']), 'درجہ اول • ستمبر 2026');
      expect(joinMeta(['احمد علی', 'نقد']), 'احمد علی • نقد');
    });
  });
}
