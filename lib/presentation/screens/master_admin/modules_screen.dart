/// ماڈیول کیٹلاگ
/// Master Admin — platform-wide module catalog view (modules_catalog).
/// Catalog rows are seeded by migration 003; per-tenant enablement is
/// managed on the madrasa detail screen.

import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:madrasa_360/core/design/m360.dart';
import 'package:madrasa_360/core/errors/error_boundary.dart';

import '../../../core/constants/app_colors.dart';
import '../../../core/constants/app_typography.dart';
import 'widgets/ma_widgets.dart';

class ModulesScreen extends StatefulWidget {
  const ModulesScreen({super.key});

  @override
  State<ModulesScreen> createState() => _ModulesScreenState();
}

class _ModulesScreenState extends State<ModulesScreen> {
  final _client = Supabase.instance.client;

  bool _loading = true;
  String? _error;
  List<Map<String, dynamic>> _modules = [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final rows = await _client
          .from('modules_catalog')
          .select('module, name, name_urdu, description')
          .order('module');
      _modules = List<Map<String, dynamic>>.from(rows);
    } catch (e, st) {
      // CODE-H2: raw error logged via ErrorBoundary; UI gets only the
      // safe Urdu message (retry action stays on the error state).
      _error = ErrorBoundary.handleErrorSimple(e, st, tag: 'master/modules');
    }
    if (mounted) setState(() => _loading = false);
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const LoadingWidget(message: 'ماڈیولز لوڈ ہو رہے ہیں…');
    }
    if (_error != null) {
      return EmptyStateWidget(
        icon: Icons.error_outline,
        title: 'ماڈیول دستیاب نہیں',
        message: _error,
        actionLabel: 'دوبارہ کوشش کریں',
        onAction: _load,
      );
    }
    if (_modules.isEmpty) {
      return const EmptyStateWidget(
        icon: Icons.extension_outlined,
        title: 'کیٹلاگ خالی ہے',
        message: 'کیٹلاگ بھرنے کے لیے migration 003_tenant_modules.sql چلائیں۔',
      );
    }
    return RefreshIndicator(
      onRefresh: _load,
      // Constrained width keeps cards a sane size on desktop; the column
      // count adapts to the available width.
      child: M360ConstrainedWidth(
        child: LayoutBuilder(
          builder: (context, constraints) {
            final width = constraints.maxWidth;
            final cols = width >= 1100
                ? 4
                : width >= 720
                    ? 3
                    : 2;
            // Cell height is content-derived, never the old fixed
            // `childAspectRatio: 1.25` (phase 5 fixed-card audit): a
            // card holds title 32 + Urdu name 36 + description 60
            // (2 lines) + gap 4 + key 30 + padding 24 = 186dp, +4 slack
            // = 190dp at text scale 1.0. The 1.25 ratio gave 127dp
            // cells at 360dp and overflowed by ~59dp; it only fit on
            // wide screens. Realised through the aspect ratio so the
            // height follows the width; text scale grows the cells
            // (same clamp as M360StatGrid).
            final cellWidth =
                (width - 2 * M360Spacing.md - (cols - 1) * 10) / cols;
            final scale =
                MediaQuery.textScalerOf(context).scale(1).clamp(1.0, 2.0);
            return GridView.builder(
              padding: const EdgeInsets.all(M360Spacing.md),
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: cols,
                childAspectRatio: cellWidth / (190.0 * scale),
                crossAxisSpacing: 10,
                mainAxisSpacing: 10,
              ),
              itemCount: _modules.length,
              itemBuilder: (context, i) => ModuleCard(module: _modules[i]),
            );
          },
        ),
      ),
    );
  }
}

/// One module catalog card.
///
/// Extracted from the grid builder (phase 5) so the card can be pumped
/// on its own in a widget test at 360dp. Content unchanged: title row,
/// Urdu name, description (max 2 lines), module key. The `Spacer`
/// absorbs any spare height so short cards (no Urdu name) still fill
/// their cell evenly.
class ModuleCard extends StatelessWidget {
  const ModuleCard({super.key, required this.module});

  final Map<String, dynamic> module;

  @override
  Widget build(BuildContext context) {
    final m = module;
    final nameUrdu = (m['name_urdu'] as String?) ?? '';
    return M360Card(
      margin: EdgeInsets.zero,
      padding: const EdgeInsets.all(M360Spacing.sm),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.extension,
                  color: context.fg(AppColors.primary), size: 22),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  (m['name'] as String?) ?? (m['module'] as String),
                  style: AppTypography.titleSmall
                      .copyWith(fontWeight: FontWeight.bold),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
          if (nameUrdu.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: M360Spacing.xxs),
              child: Text(nameUrdu,
                  style: AppTypography.bodyMedium,
                  textDirection: TextDirection.rtl),
            ),
          const Spacer(),
          Text(
            (m['description'] as String?) ?? '',
            style: AppTypography.bodySmall.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
          const SizedBox(height: 4),
          Text(
            m['module'] as String,
            style: AppTypography.labelSmall.copyWith(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
              fontFamily: AppTypography.nastaliqFamily,
            ),
          ),
        ],
      ),
    );
  }
}
