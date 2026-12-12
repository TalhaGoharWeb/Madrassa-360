/// میری جماعتیں — استاد کی تفویض شدہ جماعتیں
/// The teacher's own classes (Phase 7a).
///
/// Lists ONLY the classes assigned to the signed-in teacher
/// ([teacherAssignmentsProvider], tenant-scoped). Tapping a class opens
/// attendance pre-selected for that class.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/constants/app_colors.dart';
import '../../../core/constants/app_permissions.dart';
import '../../../core/constants/app_typography.dart';
import '../../../core/design/m360.dart';
import '../../../providers/auth_provider.dart';
import '../../../providers/teacher_portal_provider.dart';
import '../../shell/shell_page_body.dart';
import '../teacher/attendance_screen.dart';

class MyClassesScreen extends ConsumerWidget {
  const MyClassesScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final assignmentsAsync = ref.watch(teacherAssignmentsProvider);

    return ShellPageBody(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      child: assignmentsAsync.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (_, __) => Center(
          child: Text(
            'جماعتیں لوڈ کرنے میں خطا',
            style: AppTypography.labelNastaliq,
          ),
        ),
        data: (assignments) {
          if (assignments.isEmpty) {
            return Center(
              child: Padding(
                padding: const EdgeInsets.all(M360Spacing.xl),
                child: Text(
                  'ابھی کوئی جماعت تفویض نہیں',
                  style: AppTypography.labelNastaliq.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                  textAlign: TextAlign.center,
                ),
              ),
            );
          }
          return ListView.separated(
            padding: const EdgeInsets.all(M360Spacing.md),
            itemCount: assignments.length,
            separatorBuilder: (_, __) => const SizedBox(height: 10),
            itemBuilder: (context, i) {
              final a = assignments[i];
              final subtitle = [
                if (a.subject.isNotEmpty) a.subject,
                if (a.academicYear != null && a.academicYear!.isNotEmpty)
                  a.academicYear!,
              ].join(' • ');
              // REG-P2-008: the tap used to push AttendanceScreen
              // unconditionally, bypassing the shell's attendance-permission
              // filter (nav_destinations.dart: attendance requires
              // attendance.mark OR attendance.view). Apply the same check
              // here; without it, show an honest denial and stay put.
              // AttendanceScreen itself also gates (defence in depth).
              final canSeeAttendance = ref.watch(
                      hasPermissionProvider(AppPermissions.markAttendance)) ||
                  ref.watch(
                      hasPermissionProvider(AppPermissions.viewAttendance));
              return InkWell(
                onTap: () {
                  if (!canSeeAttendance) {
                    showM360SnackBar(
                      context,
                      'آپ کو حاضری دیکھنے یا درج کرنے کی اجازت نہیں ہے',
                      isError: true,
                    );
                    return;
                  }
                  Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) =>
                          AttendanceScreen(initialClassId: a.classId),
                    ),
                  );
                },
                borderRadius: BorderRadius.circular(12),
                child: Container(
                  padding: const EdgeInsets.all(M360Spacing.md),
                  decoration: BoxDecoration(
                    color: Theme.of(context).colorScheme.surface,
                    borderRadius: BorderRadius.circular(12),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: 0.05),
                        blurRadius: 10,
                        offset: const Offset(0, 2),
                      ),
                    ],
                  ),
                  child: Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: context
                              .fg(AppColors.primary.withValues(alpha: 0.1)),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Icon(
                          Icons.school_outlined,
                          color: context.fg(AppColors.primary),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(a.className, style: AppTypography.titleMedium),
                            if (subtitle.isNotEmpty)
                              Text(subtitle,
                                  style: AppTypography.labelNastaliq.copyWith(
                                    fontSize: 15,
                                    color: Theme.of(context)
                                        .colorScheme
                                        .onSurfaceVariant,
                                  )),
                          ],
                        ),
                      ),
                      Icon(
                        Icons.chevron_left,
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ],
                  ),
                ),
              );
            },
          );
        },
      ),
    );
  }
}
