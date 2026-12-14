/// ڈیش بورڈ فریم ورک — شیڈول سلاٹ
/// Dashboard framework — schedule slot.
///
/// Watches a day-schedule provider and renders its events in a
/// [DayTimeline]. Loading and error are honest states (Wave H:
/// `valueOrNull ?? []` rendered a failed load as «آج کے لیے کوئی
/// شیڈول درج نہیں ہے» — fake-empty). Error carries a retry that
/// invalidates the schedule provider.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:madrasa_360/core/design/m360.dart';

import '../../../providers/day_schedule_provider.dart';
import 'day_timeline.dart';

/// Renders 'آج کا شیڈول' from a day-schedule provider.
class ScheduleSlot extends ConsumerWidget {
  /// e.g. [teacherDayScheduleProvider].
  final FutureProvider<List<DayScheduleEvent>> scheduleProvider;

  const ScheduleSlot({super.key, required this.scheduleProvider});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheduleAsync = ref.watch(scheduleProvider);
    return scheduleAsync.when(
      loading: () => const DayTimeline(
        events: [],
        emptyMessage: 'آج کا شیڈول لوڈ ہو رہا ہے...',
      ),
      error: (_, __) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const DayTimeline(
            events: [],
            emptyMessage: 'آج کا شیڈول لوڈ نہیں ہو سکا — انٹرنیٹ چیک کریں',
          ),
          const SizedBox(height: 8),
          M360SecondaryButton(
            label: 'دوبارہ کوشش کریں',
            compact: true,
            onPressed: () => ref.invalidate(scheduleProvider),
          ),
        ],
      ),
      data: (schedule) => DayTimeline.fromSchedule(schedule: schedule),
    );
  }
}
