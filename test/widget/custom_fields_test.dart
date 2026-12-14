/// اپنے خانے — ویجٹ ٹیسٹ
/// Custom fields widget tests (phase 14g): settings list + create
/// + deactivate at 360px, permission gating, form section per type
/// with required enforcement, profile rows, dark pump.
///
/// Data comes from a fake repository via provider override; the
/// real screens, providers and permission gates run.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:madrasa_360/core/constants/app_permissions.dart';
import 'package:madrasa_360/core/services/tenant_context.dart';
import 'package:madrasa_360/core/theme/app_theme.dart';
import 'package:madrasa_360/data/models/custom_field.dart';
import 'package:madrasa_360/data/repositories/custom_fields_repository.dart';
import 'package:madrasa_360/presentation/screens/common/custom_fields_section.dart';
import 'package:madrasa_360/presentation/screens/settings/custom_fields_screen.dart';
import 'package:madrasa_360/providers/auth_provider.dart';
import 'package:madrasa_360/providers/custom_fields_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'fake_auth_repository.dart';

class FakeCustomFieldsRepository implements ICustomFieldsRepository {
  final List<CustomFieldDefinition> store = [
    const CustomFieldDefinition(
      id: 'blood',
      tenantId: 't1',
      entity: CustomFieldEntity.student,
      labelUrdu: 'بلڈ گروپ',
      type: CustomFieldType.select,
      options: ['A+', 'B+'],
      isRequired: true,
      sortOrder: 0,
    ),
    const CustomFieldDefinition(
      id: 'route',
      tenantId: 't1',
      entity: CustomFieldEntity.student,
      labelUrdu: 'ٹرانسپورٹ روٹ',
      sortOrder: 1,
    ),
    const CustomFieldDefinition(
      id: 'old',
      tenantId: 't1',
      entity: CustomFieldEntity.student,
      labelUrdu: 'پرانا خانہ',
      sortOrder: 2,
      isActive: false,
    ),
  ];

  @override
  Future<List<CustomFieldDefinition>> listDefinitions({
    required String tenantId,
    required CustomFieldEntity entity,
  }) async =>
      store.where((d) => d.entity == entity).toList();

  @override
  Future<List<CustomFieldDefinition>> cachedDefinitions({
    required String tenantId,
    required CustomFieldEntity entity,
  }) =>
      listDefinitions(tenantId: tenantId, entity: entity);

  @override
  Future<CustomFieldDefinition> saveDefinition(
    CustomFieldDefinition definition,
  ) async {
    store.removeWhere((d) => d.id == definition.id);
    store.add(definition);
    return definition;
  }

  @override
  Future<CustomFieldDefinition> setActive({
    required String id,
    required bool isActive,
  }) async {
    final index = store.indexWhere((d) => d.id == id);
    final updated = store[index].copyWith(isActive: isActive);
    store[index] = updated;
    return updated;
  }
}

void main() {
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await initializeDateFormatting('ur');
    await Supabase.initialize(
      url: 'http://127.0.0.1:54321',
      publishableKey: 'widget-test-anon-key',
    );
  });

  late FakeAuthRepository fakeAuth;
  late FakeCustomFieldsRepository fakeRepo;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    fakeAuth = FakeAuthRepository();
    fakeRepo = FakeCustomFieldsRepository();
  });

  tearDown(() => fakeAuth.dispose());

  Future<void> pump(
    WidgetTester tester,
    Widget screen, {
    Set<String> permissions = const {AppPermissions.manageSettings},
    bool dark = false,
  }) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final container = ProviderContainer(
      overrides: [
        authRepositoryProvider.overrideWithValue(fakeAuth),
        currentTenantIdProvider.overrideWithValue('t1'),
        userPermissionsProvider.overrideWithValue(permissions),
        customFieldsRepositoryProvider.overrideWithValue(fakeRepo),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppTheme.lightTheme,
          darkTheme: AppTheme.darkTheme,
          themeMode: dark ? ThemeMode.dark : ThemeMode.light,
          home: Scaffold(body: screen),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  group('settings screen', () {
    testWidgets('lists active + deactivated fields at 360px', (tester) async {
      await pump(tester, const CustomFieldsScreen());
      expect(find.text('اپنے خانے'), findsOneWidget);
      expect(find.text('بلڈ گروپ'), findsOneWidget);
      expect(find.text('ٹرانسپورٹ روٹ'), findsOneWidget);
      await tester.scrollUntilVisible(find.text('پرانا خانہ'), 120,
          scrollable: find.byType(Scrollable).first);
      expect(find.text('پرانا خانہ'), findsOneWidget);
      expect(find.textContaining('غیر فعال'), findsWidgets);
      expect(find.text('نیا خانہ'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('no settings.update → honest no-access', (tester) async {
      await pump(tester, const CustomFieldsScreen(), permissions: {});
      expect(find.text('رسائی نہیں'), findsOneWidget);
      expect(find.text('نیا خانہ'), findsNothing);
    });

    testWidgets('create a select field through the dialog', (tester) async {
      await pump(tester, const CustomFieldsScreen());
      await tester.tap(find.text('نیا خانہ'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.widgetWithText(TextFormField, 'خانے کا نام (اردو)'),
        'ہاسٹل کمرہ',
      );
      await tester.tap(find.text('محفوظ کریں'));
      await tester.pumpAndSettle();
      expect(
        fakeRepo.store.any((d) => d.labelUrdu == 'ہاسٹل کمرہ'),
        isTrue,
      );
      await tester.scrollUntilVisible(find.text('ہاسٹل کمرہ'), 120,
          scrollable: find.byType(Scrollable).first);
      expect(find.text('ہاسٹل کمرہ'), findsOneWidget);
    });

    testWidgets('deactivate keeps the field listed as inactive',
        (tester) async {
      await pump(tester, const CustomFieldsScreen());
      await tester.tap(find.byTooltip('غیر فعال کریں').first);
      await tester.pumpAndSettle();
      expect(
          fakeRepo.store.firstWhere((d) => d.id == 'blood').isActive, isFalse);
      expect(find.text('بلڈ گروپ'), findsOneWidget);
    });

    testWidgets('dark pump renders', (tester) async {
      await pump(tester, const CustomFieldsScreen(), dark: true);
      expect(find.text('بلڈ گروپ'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('form section', () {
    Widget formHarness(
      GlobalKey<FormState> formKey,
      ValueChanged<Map<String, Object?>> onChanged, {
      Map<String, dynamic> initial = const {},
    }) =>
        SingleChildScrollView(
          child: Form(
            key: formKey,
            child: CustomFieldsSection(
              entity: CustomFieldEntity.student,
              initialValues: initial,
              onChanged: onChanged,
            ),
          ),
        );

    testWidgets('renders active fields only, required enforced',
        (tester) async {
      final formKey = GlobalKey<FormState>();
      Map<String, Object?> edited = {};
      await pump(tester, formHarness(formKey, (v) => edited = v));
      expect(find.text('مزید کوائف'), findsOneWidget);
      expect(find.text('بلڈ گروپ *'), findsOneWidget);
      expect(find.text('ٹرانسپورٹ روٹ'), findsOneWidget);
      // Deactivated field never renders in the form.
      expect(find.text('پرانا خانہ'), findsNothing);

      // Required select empty → form invalid.
      expect(formKey.currentState!.validate(), isFalse);
      await tester.pumpAndSettle();
      expect(find.textContaining('درج کریں'), findsWidgets);

      // Pick a value → valid + emitted.
      await tester.tap(find.text('منتخب کریں'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('A+').last);
      await tester.pumpAndSettle();
      expect(formKey.currentState!.validate(), isTrue);
      expect(edited['blood'], 'A+');
    });

    testWidgets('stored values seed the form (edit)', (tester) async {
      final formKey = GlobalKey<FormState>();
      Map<String, Object?> edited = {};
      await pump(
        tester,
        formHarness(
          formKey,
          (v) => edited = v,
          initial: {'blood': 'B+', 'route': 'روٹ 5', 'old': 'محفوظ'},
        ),
      );
      expect(find.text('B+'), findsOneWidget);
      expect(find.text('روٹ 5'), findsOneWidget);
      expect(formKey.currentState!.validate(), isTrue);
      // Seeded emission preserves untouched values.
      expect(edited['blood'], 'B+');
      expect(edited['route'], 'روٹ 5');
    });

    testWidgets('dark form pump renders', (tester) async {
      final formKey = GlobalKey<FormState>();
      await pump(tester, formHarness(formKey, (_) {}), dark: true);
      expect(find.text('مزید کوائف'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('profile rows', () {
    testWidgets('shows recorded active values, hides deactivated',
        (tester) async {
      await pump(
        tester,
        const SingleChildScrollView(
          child: CustomValuesRows(
            entity: CustomFieldEntity.student,
            values: {'blood': 'A+', 'old': 'چھپا ہوا'},
          ),
        ),
      );
      expect(find.text('مزید کوائف'), findsOneWidget);
      expect(find.text('بلڈ گروپ'), findsOneWidget);
      expect(find.text('A+'), findsOneWidget);
      expect(find.text('چھپا ہوا'), findsNothing);
      // Unrecorded active field does not render.
      expect(find.text('ٹرانسپورٹ روٹ'), findsNothing);
    });

    testWidgets('nothing recorded → renders nothing', (tester) async {
      await pump(
        tester,
        const CustomValuesRows(
          entity: CustomFieldEntity.student,
          values: {},
        ),
      );
      expect(find.text('مزید کوائف'), findsNothing);
    });
  });
}
