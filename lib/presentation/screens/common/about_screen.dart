/// بارے میں اسکرین
/// About Screen — product info, tenant (institution) info, contact.
///
/// Institution identity (name, city, phone, email, address, logo) is
/// loaded per-tenant from [tenantBrandingProvider] — nothing is
/// hard-coded. The developer credit section below is shown at the
/// product owner's explicit request (2026-09-30).
///
/// Renders inside [AppShell] via [ShellPageBody] (no nested Scaffold or
/// AppBar); the tenant-tinted gradient hero is the page's visual identity.

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/config/app_config.dart';
import '../../../core/constants/app_colors.dart';
import '../../../core/constants/app_typography.dart';
import '../../../core/design/m360.dart';
import '../../../core/widgets/tenant_logo.dart';
import '../../../providers/tenant_branding_provider.dart';
import '../../shell/shell_page_body.dart';

class AboutScreen extends ConsumerStatefulWidget {
  const AboutScreen({super.key});

  @override
  ConsumerState<AboutScreen> createState() => _AboutScreenState();
}

class _AboutScreenState extends ConsumerState<AboutScreen> {
  bool _isUrdu = true; // language toggle

  // ── Product description (tenant-agnostic, no personal data) ──────

  static const _descUrdu =
      'مدرسہ 360 ایک مکمل ڈیجیٹل انتظامی نظام ہے جو مدارس کے ریکارڈ، طلباء، '
      'عملے اور روزمرہ کے انتظامی امور کو آسان، منظم اور جدید انداز میں '
      'سنبھالنے میں مدد فراہم کرتا ہے۔ اس کا مقصد کاغذی رجسٹروں اور بکھرے ہوئے '
      'ریکارڈ کی جگہ ایک محفوظ اور مرکزی نظام فراہم کرنا ہے، تاکہ مہتمم، '
      'اساتذہ اور عملہ اپنا قیمتی وقت تعلیم و تربیت پر لگا سکیں۔';

  static const _descEnglish =
      'Madrasa 360 is a complete digital management system that helps '
      'madrassas manage their records, students, staff, and day-to-day '
      'operations in an easy, organised, and modern way. Its purpose is to '
      'replace paper registers and scattered records with one secure, '
      'central system — so the administration, teachers and staff can spend '
      'their valuable time on teaching and training instead of paperwork.';

  // ── What the product covers (honest module list) ────────────────

  static const _featuresUrdu = <String>[
    'طلباء کا مکمل ریکارڈ — داخلہ، درجہ جات اور حاضری',
    'عملے اور اساتذہ کا انتظام',
    'فیس، وصولی، اخراجات اور مکمل مالی حساب کتاب',
    'امتحانات، نتائج اور رزلٹ کارڈ',
    'لائبریری کا انتظام',
    'اعلانات، اطلاعات اور اسناد',
    'کردار کے مطابق رسائی — مہتمم، استاد، دفتر دار، محاسب اور دیگر',
    'رپورٹس، پرنٹ اور ادارے کا اپنا لوگو',
  ];

  static const _featuresEnglish = <String>[
    'Complete student records — admission, classes and attendance',
    'Staff and teacher management',
    'Fees, collections, expenses and full financial accounting',
    'Examinations, results and result cards',
    'Library management',
    'Announcements, notifications and certificates',
    'Role-based access — principal, teacher, clerk, accountant and more',
    'Reports, printing and the institution\u2019s own logo',
  ];

  // ── Developer credit (shown at the product owner's request) ─────

  static const _developerName = 'محمد طلحہ بن فرید الفاروقی';
  static const _developerPhone = '03170008311';

  // ── Helpers ───────────────────────────────────────────────

  void _copy(BuildContext ctx, String text, String label) {
    Clipboard.setData(ClipboardData(text: text));
    showM360SnackBar(ctx, '$label کاپی ہو گیا');
  }

  @override
  Widget build(BuildContext context) {
    final branding = ref.watch(tenantBrandingProvider).valueOrNull;
    final headerColor = branding?.primaryColor ?? AppColors.primary;
    final headerDark = branding?.secondaryColor ?? AppColors.primaryDark;
    // Hero foreground at full strength from the tenant colour itself
    // (sweep W3 C5): white at 0.7 alpha failed AA on light tenant
    // primaries and on the brand gradient alike. onColorFor picks
    // black/white by measured contrast against the tenant primary.
    final heroForeground = AppColors.onColorFor(headerColor);

    return ShellPageBody(
      child: ListView(
        padding: EdgeInsets.zero,
        children: [
          // ── Tenant-tinted hero ──────────────
          Container(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                colors: [headerColor, headerDark],
                begin: Alignment.topRight,
                end: Alignment.bottomLeft,
              ),
              borderRadius:
                  const BorderRadius.vertical(bottom: Radius.circular(24)),
            ),
            padding: const EdgeInsets.fromLTRB(20, 28, 20, 32),
            child: Column(
              children: [
                // The tenant's own logo (neutral mark if unset)
                const TenantLogo(size: 80, circular: true),
                const SizedBox(height: 12),
                TenantNameText(
                  style: AppTypography.headingSmall
                      .copyWith(color: heroForeground),
                ),
                const SizedBox(height: 4),
                Text(
                  '\u2066v${AppConfig.appVersion}\u2069',
                  style:
                      AppTypography.bodySmall.copyWith(color: heroForeground),
                ),
              ],
            ),
          ),

          Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // ── Language Toggle ──────────────────
                _LanguageToggle(
                  isUrdu: _isUrdu,
                  accent: headerColor,
                  onToggle: (v) => setState(() => _isUrdu = v),
                ),
                const SizedBox(height: 20),

                // ── Product Description ──────────────
                _SectionCard(
                  accent: headerColor,
                  header: _isUrdu ? 'منصوبے کے بارے میں' : 'About the Product',
                  headerIcon: Icons.info_outline,
                  child: Text(
                    _isUrdu ? _descUrdu : _descEnglish,
                    style: AppTypography.bodyMedium,
                    textAlign: TextAlign.justify,
                  ),
                ),
                const SizedBox(height: 16),

                // ── What Madrassa 360 covers ─────────
                _SectionCard(
                  accent: headerColor,
                  header: _isUrdu
                      ? 'مدرسہ 360 میں کیا شامل ہے'
                      : 'What\u2019s Inside',
                  headerIcon: Icons.grid_view_outlined,
                  child: Column(
                    children: [
                      for (var i = 0;
                          i <
                              (_isUrdu ? _featuresUrdu : _featuresEnglish)
                                  .length;
                          i++)
                        _FeatureRow(
                          text: (_isUrdu ? _featuresUrdu : _featuresEnglish)[i],
                          accent: headerColor,
                          isLast: i ==
                              (_isUrdu ? _featuresUrdu : _featuresEnglish)
                                      .length -
                                  1,
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: 16),

                // ── Institution (tenant) info ────────
                _SectionCard(
                  accent: headerColor,
                  header: _isUrdu ? 'مدرسے کی معلومات' : 'Institution',
                  headerIcon: Icons.mosque_outlined,
                  child: Column(
                    children: [
                      _InfoRow(
                        label: _isUrdu ? 'مدرسہ' : 'Institution',
                        isUrdu: _isUrdu,
                        value: branding?.displayName(urdu: _isUrdu) ?? '—',
                      ),
                      _InfoRow(
                        label: _isUrdu ? 'پتہ' : 'Address',
                        value: (branding?.locationLine.isNotEmpty == true)
                            ? branding!.locationLine
                            : '—',
                      ),
                      _InfoRow(
                        label: _isUrdu ? 'فون' : 'Phone',
                        value: (branding?.phone?.isNotEmpty == true)
                            ? branding!.phone!
                            : '—',
                      ),
                      _InfoRow(
                        label: _isUrdu ? 'ای میل' : 'Email',
                        value: (branding?.email?.isNotEmpty == true)
                            ? branding!.email!
                            : '—',
                        isLast: true,
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 16),

                // ── Contact the administration ───────
                if (branding?.hasContact == true) ...[
                  _SectionCard(
                    accent: headerColor,
                    header: _isUrdu ? 'انتظامیہ سے رابطہ' : 'Contact',
                    headerIcon: Icons.contact_support_outlined,
                    child: Column(
                      children: [
                        if (branding?.phone?.isNotEmpty == true)
                          _ContactButton(
                            icon: Icons.phone,
                            label: _isUrdu ? 'فون کریں' : 'Call',
                            subtitle: branding!.phone!,
                            color: AppColors.success,
                            onTap: () => _copy(context, branding.phone!,
                                _isUrdu ? 'نمبر' : 'Number'),
                          ),
                        if (branding?.phone?.isNotEmpty == true &&
                            branding?.email?.isNotEmpty == true)
                          const SizedBox(height: 12),
                        if (branding?.email?.isNotEmpty == true)
                          _ContactButton(
                            icon: Icons.email,
                            label: _isUrdu ? 'ای میل' : 'Email',
                            subtitle: branding!.email!,
                            color: AppColors.primary,
                            onTap: () => _copy(context, branding.email!,
                                _isUrdu ? 'ای میل' : 'Email'),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 16),
                ],

                // ── App Info ─────────────────────────
                _SectionCard(
                  accent: headerColor,
                  header: _isUrdu ? 'ایپ کی معلومات' : 'App Information',
                  headerIcon: Icons.phone_android_outlined,
                  child: Column(
                    children: [
                      _InfoRow(
                        label: _isUrdu ? 'ایپ کا نام' : 'App Name',
                        isUrdu: _isUrdu,
                        value: AppConfig.appName,
                      ),
                      _InfoRow(
                        label: _isUrdu ? 'ورژن' : 'Version',
                        value: '\u2066${AppConfig.appVersion}\u2069',
                        isLast: true,
                      ),
                    ],
                  ),
                ),

                // ── Developer credit ─────────────────
                _SectionCard(
                  accent: headerColor,
                  header: _isUrdu ? 'ڈویلپر' : 'Developer',
                  headerIcon: Icons.code_outlined,
                  child: Column(
                    children: [
                      _InfoRow(
                        label: _isUrdu ? 'ڈویلپر' : 'Developer',
                        isUrdu: _isUrdu,
                        value: _developerName,
                      ),
                      _InfoRow(
                        label: _isUrdu ? 'فون نمبر' : 'Phone',
                        isUrdu: _isUrdu,
                        value: _developerPhone,
                        isLast: true,
                      ),
                      const SizedBox(height: 12),
                      _ContactButton(
                        icon: Icons.phone,
                        label: _isUrdu ? 'رابطہ کریں' : 'Contact',
                        subtitle: _developerPhone,
                        color: AppColors.success,
                        onTap: () => _copy(context, _developerPhone,
                            _isUrdu ? 'نمبر' : 'Number'),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 16),

                const SizedBox(height: 32),

                // ── Footer ───────────────────────────
                Center(
                  child: Column(
                    children: [
                      Text(
                        AppConfig.appNameEnglish,
                        style: AppTypography.bodySmall.copyWith(
                            color:
                                Theme.of(context).colorScheme.onSurfaceVariant),
                      ),
                      const SizedBox(height: 24),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

// ═══════════════════════════════════════════════════════════════
// Shared small widgets
// ═══════════════════════════════════════════════════════════════

class _LanguageToggle extends StatelessWidget {
  final bool isUrdu;
  final Color accent;
  final ValueChanged<bool> onToggle;

  const _LanguageToggle(
      {required this.isUrdu, required this.accent, required this.onToggle});

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Theme.of(context).dividerColor),
      ),
      padding: const EdgeInsets.all(M360Spacing.xxs),
      child: Row(
        children: [
          _Tab(
              label: 'اردو',
              active: isUrdu,
              accent: accent,
              onTap: () => onToggle(true)),
          _Tab(
              label: 'English',
              active: !isUrdu,
              accent: accent,
              onTap: () => onToggle(false)),
        ],
      ),
    );
  }
}

class _Tab extends StatelessWidget {
  final String label;
  final bool active;
  final Color accent;
  final VoidCallback onTap;

  const _Tab(
      {required this.label,
      required this.active,
      required this.accent,
      required this.onTap});

  @override
  Widget build(BuildContext context) {
    return Expanded(
      // Segment semantics: button + selected (was a bare
      // GestureDetector — invisible to TalkBack as a control).
      child: Semantics(
        button: true,
        selected: active,
        label: label,
        onTap: onTap,
        child: ExcludeSemantics(
          child: GestureDetector(
            onTap: onTap,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 200),
              constraints: const BoxConstraints(minHeight: 44),
              alignment: Alignment.center,
              padding: const EdgeInsets.symmetric(vertical: 10),
              decoration: BoxDecoration(
                color: active ? accent : Colors.transparent,
                borderRadius: BorderRadius.circular(9),
              ),
              child: Text(
                label,
                textAlign: TextAlign.center,
                style: (AppTypography.isUrduText(label)
                        ? AppTypography.labelNastaliq
                        : AppTypography.labelLarge)
                    .copyWith(
                  color: active
                      ? AppColors.onColorFor(accent)
                      : Theme.of(context).colorScheme.onSurfaceVariant,
                  fontWeight: active ? FontWeight.bold : FontWeight.normal,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _SectionCard extends StatelessWidget {
  final String header;
  final IconData headerIcon;
  final Widget child;
  final Color accent;

  const _SectionCard({
    required this.header,
    required this.headerIcon,
    required this.child,
    this.accent = AppColors.primary,
  });

  @override
  Widget build(BuildContext context) {
    return M360Card(
      padding: EdgeInsets.zero,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Header band
          Container(
            padding: const EdgeInsets.symmetric(
                horizontal: M360Spacing.md, vertical: M360Spacing.sm),
            decoration: BoxDecoration(
              color: accent.withValues(alpha: 0.08),
              borderRadius:
                  const BorderRadius.vertical(top: Radius.circular(12)),
            ),
            child: Row(
              children: [
                Icon(headerIcon, color: context.fg(accent), size: 20),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    header,
                    style: AppTypography.titleMedium
                        .copyWith(color: context.fg(accent)),
                  ),
                ),
              ],
            ),
          ),
          // Content
          Padding(
            padding: const EdgeInsets.all(M360Spacing.md),
            child: child,
          ),
        ],
      ),
    );
  }
}

class _FeatureRow extends StatelessWidget {
  final String text;
  final Color accent;
  final bool isLast;

  const _FeatureRow({
    required this.text,
    required this.accent,
    this.isLast = false,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: M360Spacing.xs),
              child: Icon(Icons.check_circle_outline,
                  color: context.fg(accent), size: 18),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                text,
                style: AppTypography.bodyMedium,
                textAlign: TextAlign.start,
              ),
            ),
          ],
        ),
        if (!isLast) const Divider(height: 20),
      ],
    );
  }
}

class _ContactButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final String subtitle;
  final Color color;
  final VoidCallback onTap;

  const _ContactButton({
    required this.icon,
    required this.label,
    required this.subtitle,
    required this.color,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return M360TappableCard(
      padding:
          const EdgeInsets.symmetric(horizontal: M360Spacing.md, vertical: 14),
      onTap: onTap,
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: context.fg(color).withValues(alpha: 0.15),
              shape: BoxShape.circle,
            ),
            child: Icon(icon, color: context.fg(color), size: 22),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  style: (AppTypography.isUrduText(label)
                          ? AppTypography.labelNastaliq.copyWith(
                              fontSize: 17,
                              fontWeight: FontWeight.normal,
                            )
                          : AppTypography.bodyMedium)
                      .copyWith(color: context.fg(color)),
                ),
                M360LatinText(
                  subtitle,
                  style: AppTypography.bodySmall.copyWith(
                      color: Theme.of(context).colorScheme.onSurfaceVariant),
                ),
              ],
            ),
          ),
          Icon(Icons.arrow_back_ios,
              size: 14, color: context.fg(color).withValues(alpha: 0.6)),
        ],
      ),
    );
  }
}

class _InfoRow extends StatelessWidget {
  final String label;
  final String value;
  final bool isLast;
  final bool isUrdu;

  const _InfoRow({
    required this.label,
    required this.value,
    this.isLast = false,
    this.isUrdu = true,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Row(
          children: [
            Expanded(
              flex: 2,
              child: Text(label,
                  style: (isUrdu
                          ? AppTypography.labelNastaliq.copyWith(fontSize: 15)
                          : AppTypography.bodySmall)
                      .copyWith(
                          color:
                              Theme.of(context).colorScheme.onSurfaceVariant)),
            ),
            Expanded(
              flex: 3,
              child: Text(value,
                  style: (isUrdu
                          ? AppTypography.labelNastaliq.copyWith(
                              fontSize: 16, fontWeight: FontWeight.normal)
                          : AppTypography.bodyMedium)
                      .copyWith(fontWeight: FontWeight.w600),
                  textAlign: TextAlign.start),
            ),
          ],
        ),
        if (!isLast) const Divider(height: 20),
      ],
    );
  }
}
