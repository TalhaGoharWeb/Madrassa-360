part of 'parent_portal_screen.dart';

// Wave H split: daily records / homework / timetable / hostel-books tabs
// (moved verbatim, same library).

// ─────────────────────────────────────────────
// حفظ و نماز
// ─────────────────────────────────────────────

class _DailyRecordsTab extends ConsumerWidget {
  const _DailyRecordsTab({required this.childId});

  final String childId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final childIds =
        ref.watch(parentChildIdsProvider).valueOrNull ?? const <String>[];
    // A failed load must not masquerade as no-record (valueOrNull
    // fake-empty, UI medium remainder).
    final progressAsync = ref.watch(parentHifzProgressProvider);
    final hifzAsync = ref.watch(parentHifzRecentProvider);
    final namazAsync = ref.watch(parentNamazRecentProvider);
    final tarbiyatAsync = ref.watch(parentTarbiyatRecentProvider);
    // F2: ANY failed source errors the tab — previously all four
    // had to fail, so one dead query fake-emptied its section.
    if (progressAsync.hasError ||
        hifzAsync.hasError ||
        namazAsync.hasError ||
        tarbiyatAsync.hasError) {
      return EmptyState(
        icon: Icons.error_outline,
        title: 'حفظ و نماز لوڈ نہیں ہو سکے',
        subtitle: 'انٹرنیٹ چیک کر کے دوبارہ کوشش کریں۔',
        buttonText: 'دوبارہ کوشش کریں',
        onButtonPressed: () {
          ref.invalidate(parentHifzProgressProvider);
          ref.invalidate(parentHifzRecentProvider);
          ref.invalidate(parentNamazRecentProvider);
          ref.invalidate(parentTarbiyatRecentProvider);
        },
      );
    }
    final progress = progressAsync.valueOrNull ?? const {};
    final hifz = scopeToLinkedChild<HifzDailyRecord>(
      hifzAsync.valueOrNull ?? const <HifzDailyRecord>[],
      childIds,
      childId,
      (r) => r.studentId,
    );
    final namaz = scopeToLinkedChild<NamazDailyRecord>(
      namazAsync.valueOrNull ?? const <NamazDailyRecord>[],
      childIds,
      childId,
      (r) => r.studentId,
    );
    final tarbiyat = scopeToLinkedChild<TarbiyatDailyRecord>(
      tarbiyatAsync.valueOrNull ?? const <TarbiyatDailyRecord>[],
      childIds,
      childId,
      (r) => r.studentId,
    );
    final childProgress =
        isLinkedChild(childIds, childId) ? progress[childId] : null;

    if (childProgress == null &&
        hifz.isEmpty &&
        namaz.isEmpty &&
        tarbiyat.isEmpty) {
      return const EmptyState(
        icon: Icons.menu_book_outlined,
        title: 'حفظ و نماز کا ریکارڈ نہیں',
        subtitle: 'ابھی اس طالب علم کا حفظ، نماز یا تربیت کا ریکارڈ '
            'درج نہیں ہوا۔',
      );
    }

    return ListView(
      padding: const EdgeInsets.only(bottom: 24),
      children: [
        if (childProgress != null) ...[
          _SectionTitle('حفظ کی پیش رفت'),
          AppCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  joinMeta([
                    'شعبہ: ${childProgress.track.labelUr}',
                    'مکمل پارے: ${childProgress.completedParas} از 30',
                    if (childProgress.currentPara != null)
                      'جاری پارہ: ${childProgress.currentPara}',
                  ]),
                  style: AppTypography.bodyMedium,
                ),
                const SizedBox(height: 10),
                ClipRRect(
                  borderRadius: BorderRadius.circular(8),
                  child: LinearProgressIndicator(
                    value: (childProgress.completedParas / 30).clamp(0, 1),
                    minHeight: 10,
                    color: context.fg(AppColors.primary),
                    backgroundColor:
                        context.fg(AppColors.primary).withValues(alpha: 0.12),
                  ),
                ),
                if (childProgress.targetDate != null) ...[
                  const SizedBox(height: 8),
                  Text(
                    'ہدف کی تاریخ: '
                    '${du.DateUtils.formatDateUrdu(childProgress.targetDate!)}',
                    style: AppTypography.bodySmall.copyWith(
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
        if (hifz.isNotEmpty) ...[
          _SectionTitle('حفظ کے روزانہ ریکارڈ'),
          for (final record in hifz.take(14)) _HifzRow(record: record),
        ],
        if (namaz.isNotEmpty) ...[
          _SectionTitle('نماز کا ریکارڈ'),
          for (final record in namaz.take(14)) _NamazRow(record: record),
        ],
        if (tarbiyat.isNotEmpty) ...[
          _SectionTitle('تربیت'),
          for (final record in tarbiyat.take(14)) _TarbiyatRow(record: record),
        ],
      ],
    );
  }
}

class _HifzRow extends StatelessWidget {
  const _HifzRow({required this.record});

  final HifzDailyRecord record;

  @override
  Widget build(BuildContext context) {
    final parts = <String>[
      if (record.sabaqPara != null)
        'سبق: پارہ ${record.sabaqPara}'
            '${record.sabaqGrade != null ? ' (${record.sabaqGrade!.labelUr})' : ''}',
      if (record.sabqiPara != null)
        'سبقی: پارہ ${record.sabqiPara}'
            '${record.sabqiGrade != null ? ' (${record.sabqiGrade!.labelUr})' : ''}',
      if (record.manzilPara != null)
        'منزل: پارہ ${record.manzilPara}'
            '${record.manzilGrade != null ? ' (${record.manzilGrade!.labelUr})' : ''}',
    ];
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(_urduDate(record.recordDate), style: AppTypography.titleSmall),
          if (parts.isNotEmpty)
            Text(joinMeta(parts), style: AppTypography.bodyMedium),
          if (record.listenerName != null && record.listenerName!.isNotEmpty)
            Text(
              'سننے والے: ${record.listenerName}',
              style: AppTypography.bodySmall.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
        ],
      ),
    );
  }
}

class _NamazRow extends StatelessWidget {
  const _NamazRow({required this.record});

  final NamazDailyRecord record;

  @override
  Widget build(BuildContext context) {
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(_urduDate(record.recordDate), style: AppTypography.titleSmall),
          const SizedBox(height: 6),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final prayer in Prayer.values)
                if (record.statusOf(prayer) != null)
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                    decoration: BoxDecoration(
                      color: _namazColor(record.statusOf(prayer)!)
                          .withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(16),
                    ),
                    child: Text(
                      '${prayer.labelUr}: '
                      '${record.statusOf(prayer)!.labelUr}',
                      style: AppTypography.labelMedium.copyWith(
                        color:
                            context.fg(_namazColor(record.statusOf(prayer)!)),
                      ),
                    ),
                  ),
            ],
          ),
        ],
      ),
    );
  }

  Color _namazColor(NamazStatus status) => switch (status) {
        NamazStatus.masjid => AppColors.success,
        NamazStatus.home => AppColors.info,
        NamazStatus.qada => AppColors.warning,
        NamazStatus.missed => AppColors.error,
      };
}

class _TarbiyatRow extends StatelessWidget {
  const _TarbiyatRow({required this.record});

  final TarbiyatDailyRecord record;

  @override
  Widget build(BuildContext context) {
    return AppCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(_urduDate(record.recordDate), style: AppTypography.titleSmall),
          Text(
            joinMeta([
              if (record.akhlaq != null) 'اخلاق: ${record.akhlaq} از 5',
              if (record.aadab != null) 'آداب: ${record.aadab} از 5',
              if (record.routine != null) 'معمول: ${record.routine} از 5',
            ]),
            style: AppTypography.bodyMedium,
          ),
          if (record.goal != null && record.goal!.isNotEmpty)
            Text(
              'ہدف: ${record.goal}',
              style: AppTypography.bodySmall.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
        ],
      ),
    );
  }
}

class _SectionTitle extends StatelessWidget {
  const _SectionTitle(this.title);

  final String title;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 2),
      child: Text(title, style: AppTypography.titleMedium),
    );
  }
}

// ─────────────────────────────────────────────
// گھر کا کام (Phase 14f)
// ─────────────────────────────────────────────

/// Recent class homework + this child's own completion status.
/// RLS (073) scopes assignments to the child's class and
/// completions to this child only.
class _HomeworkTab extends ConsumerWidget {
  const _HomeworkTab({required this.childId, required this.classId});

  final String childId;
  final String classId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final async = ref.watch(
      parentHomeworkProvider(
        ParentHomeworkArgs(studentId: childId, classId: classId),
      ),
    );
    return async.when(
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (_, __) => EmptyState(
        icon: Icons.error_outline,
        title: 'معلومات لوڈ نہیں ہو سکیں',
        subtitle: 'انٹرنیٹ چیک کر کے دوبارہ کوشش کریں۔',
        buttonText: 'دوبارہ کوشش کریں',
        onButtonPressed: () => ref.invalidate(parentHomeworkProvider(
          ParentHomeworkArgs(studentId: childId, classId: classId),
        )),
      ),
      data: (items) {
        if (items.isEmpty) {
          return const EmptyState(
            icon: Icons.assignment_outlined,
            title: 'کوئی گھر کا کام نہیں',
            subtitle: 'حالیہ دنوں میں اس جماعت کو کوئی کام نہیں دیا گیا۔',
          );
        }
        return ListView(
          padding: const EdgeInsets.only(bottom: 24),
          children: [
            const _SectionTitle('حالیہ گھر کا کام'),
            for (final item in items)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 6, 16, 0),
                child: AppCard(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              '${item.homework.subject} — '
                              '${item.homework.title}',
                              style: AppTypography.titleSmall,
                            ),
                          ),
                          _HomeworkStatusChip(status: item.status),
                        ],
                      ),
                      const SizedBox(height: 4),
                      Text(
                        joinMeta([
                          'دیا گیا: ${_urduDate(item.homework.assignedOn)}',
                          'مکمل کرنا ہے: ${_urduDate(item.homework.dueOn)}',
                        ]),
                        style: AppTypography.bodySmall.copyWith(
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
                      ),
                      if (item.homework.description != null &&
                          item.homework.description!.trim().isNotEmpty) ...[
                        const SizedBox(height: 4),
                        Text(
                          item.homework.description!,
                          style: AppTypography.bodyMedium,
                        ),
                      ],
                    ],
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}

class _HomeworkStatusChip extends StatelessWidget {
  const _HomeworkStatusChip({required this.status});

  /// Null = not marked yet (honest «جانچ باقی», never assumed done).
  final HomeworkStatus? status;

  @override
  Widget build(BuildContext context) {
    final (label, color) = switch (status) {
      HomeworkStatus.done => ('کر لیا', AppColors.success),
      HomeworkStatus.notDone => ('نہیں کیا', AppColors.error),
      null => ('جانچ باقی', AppColors.warning),
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Text(
        label,
        style: AppTypography.labelMedium.copyWith(color: context.fg(color)),
      ),
    );
  }
}

// ─────────────────────────────────────────────
// نظام الاوقات (Phase 15a)
// ─────────────────────────────────────────────

/// Child's class timetable, day by day (today first). Read-only;
/// RLS (075) scopes entries to this child's class.
class _TimetableTab extends ConsumerStatefulWidget {
  const _TimetableTab({required this.childId, required this.classId});

  final String childId;
  final String classId;

  @override
  ConsumerState<_TimetableTab> createState() => _TimetableTabState();
}

class _TimetableTabState extends ConsumerState<_TimetableTab> {
  int _weekday = DateTime.now().weekday;

  @override
  Widget build(BuildContext context) {
    final async = ref.watch(
      parentTimetableProvider(
        ParentHomeworkArgs(studentId: widget.childId, classId: widget.classId),
      ),
    );
    return async.when(
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (_, __) => EmptyState(
        icon: Icons.error_outline,
        title: 'معلومات لوڈ نہیں ہو سکیں',
        subtitle: 'انٹرنیٹ چیک کر کے دوبارہ کوشش کریں۔',
        buttonText: 'دوبارہ کوشش کریں',
        onButtonPressed: () => ref.invalidate(parentTimetableProvider(
          ParentHomeworkArgs(
              studentId: widget.childId, classId: widget.classId),
        )),
      ),
      data: (tt) {
        if (tt.periods.isEmpty) {
          return const EmptyState(
            icon: Icons.schedule_outlined,
            title: 'نظام الاوقات ابھی ترتیب نہیں دیا گیا',
            subtitle: 'مدرسہ نظام الاوقات بنائے گا تو یہاں نظر آئے گا۔',
          );
        }
        final grid = timetableGrid(tt.entries);
        final today = DateTime.now().weekday;
        return ListView(
          padding: const EdgeInsets.only(bottom: 24),
          children: [
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
              child: Row(
                children: [
                  for (final d in timetableWeekdayOrder)
                    Padding(
                      padding: const EdgeInsets.only(left: 8),
                      child: ChoiceChip(
                        label: Text(
                          d == today
                              ? '${timetableWeekdayUrdu[d]} (آج)'
                              : timetableWeekdayUrdu[d]!,
                        ),
                        selected: _weekday == d,
                        onSelected: (_) => setState(() => _weekday = d),
                      ),
                    ),
                ],
              ),
            ),
            const _SectionTitle('اسباق'),
            for (final p in tt.periods)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 6, 16, 0),
                child: AppCard(
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SizedBox(
                        width: 104,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(p.name, style: AppTypography.titleSmall),
                            Text(
                              p.timeRangeLabel,
                              style: AppTypography.bodySmall.copyWith(
                                color: Theme.of(context)
                                    .colorScheme
                                    .onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                          child: _cell(context, p, grid['${p.id}|$_weekday'])),
                    ],
                  ),
                ),
              ),
          ],
        );
      },
    );
  }

  Widget _cell(BuildContext context, TimetablePeriod p, TimetableEntry? e) {
    if (p.isBreak) {
      return Text(
        'وقفہ',
        style: AppTypography.bodyMedium.copyWith(
          color: Theme.of(context).colorScheme.onSurfaceVariant,
        ),
      );
    }
    if (e == null) {
      return Text(
        'کوئی سبق نہیں',
        style: AppTypography.bodyMedium.copyWith(
          color: Theme.of(context).colorScheme.onSurfaceVariant,
        ),
      );
    }
    final meta = joinMeta([
      e.teacherName,
      if (e.room != null && e.room!.trim().isNotEmpty) 'کمرہ ${e.room!.trim()}',
    ]);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(e.subject, style: AppTypography.titleSmall),
        if (meta.isNotEmpty)
          Text(
            meta,
            style: AppTypography.bodySmall.copyWith(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
      ],
    );
  }
}

/// دارالاقامہ، کتب و نقل — child's hostel room, issued books,
/// transport route/stop and masjid jamaat times (15b/15d,
/// read-only; RLS guardian clauses in migrations 076/078).
class _HostelBooksTab extends ConsumerWidget {
  const _HostelBooksTab({required this.childId});
  final String childId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final hostel = ref.watch(parentHostelProvider(childId));
    final books = ref.watch(parentBooksProvider(childId));
    final transport = ref.watch(parentTransportProvider(childId));
    final prayerTimes = ref.watch(prayerTimesProvider);
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
      children: [
        Text('دارالاقامہ', style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 8),
        hostel.when(
          loading: () => const Center(child: CircularProgressIndicator()),
          error: (_, __) => _SectionError(
            onRetry: () => ref.invalidate(parentHostelProvider(childId)),
          ),
          data: (h) => h == null
              ? const Text('بچہ دارالاقامہ میں رہائش پذیر نہیں ہے')
              : Card(
                  child: ListTile(
                    leading: const Icon(Icons.bed_outlined),
                    title: Text(h.room?.name ?? 'کمرہ'),
                    subtitle: Text(joinMeta([
                      h.room?.locationLabel,
                      if (h.allocation.bedNo != null)
                        'بستر ${h.allocation.bedNo}',
                    ])),
                  ),
                ),
        ),
        const SizedBox(height: 20),
        Text('جاری کتابیں', style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 8),
        books.when(
          loading: () => const Center(child: CircularProgressIndicator()),
          error: (_, __) => _SectionError(
            onRetry: () => ref.invalidate(parentBooksProvider(childId)),
          ),
          data: (issues) {
            final active = issues.where((i) => !i.isReturned).toList();
            if (active.isEmpty) {
              return const Text('ابھی کوئی کتاب جاری نہیں ہے');
            }
            return Column(
              children: [
                for (final i in active)
                  Card(
                    child: ListTile(
                      leading: const Icon(Icons.menu_book_outlined),
                      title: Text(i.bookTitle),
                      subtitle: Text(joinMeta([
                        'واپسی کی تاریخ: ${du.DateUtils.formatDate(i.dueAt)}',
                        if (i.isOverdue)
                          '${i.overdueDays(DateTime.now())} دن تاخیر',
                      ])),
                    ),
                  ),
              ],
            );
          },
        ),
        const SizedBox(height: 20),
        Text('ٹرانسپورٹ', style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 8),
        transport.when(
          loading: () => const Center(child: CircularProgressIndicator()),
          error: (_, __) => _SectionError(
            onRetry: () => ref.invalidate(parentTransportProvider(childId)),
          ),
          data: (t) => t == null
              ? const Text('بچہ مدرسے کی گاڑی میں سوار نہیں ہے')
              : Card(
                  child: ListTile(
                    leading: const Icon(Icons.directions_bus_outlined),
                    title: Text(t.route?.name ?? 'راستہ'),
                    subtitle: Text(joinMeta([
                      if (t.rider.stopName != null)
                        'اسٹاپ: ${t.rider.stopName}',
                      if (t.route?.driverName != null)
                        'ڈرائیور ${t.route!.driverName}',
                      t.route?.vehicleNo,
                    ])),
                  ),
                ),
        ),
        const SizedBox(height: 20),
        Text('مسجد — جماعت کے اوقات',
            style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 8),
        prayerTimes.when(
          loading: () => const Center(child: CircularProgressIndicator()),
          error: (_, __) => _SectionError(
            onRetry: () => ref.invalidate(prayerTimesProvider),
          ),
          data: (times) {
            final set = times.where((t) => t.isSet).toList();
            if (set.isEmpty) {
              return const Text('ابھی اوقات درج نہیں ہیں');
            }
            return Column(
              children: [
                for (final t in set)
                  Card(
                    child: ListTile(
                      leading: const Icon(Icons.mosque_outlined),
                      title: Text(t.prayer.labelUr),
                      subtitle: Text(joinMeta([
                        'اذان ${prayerTimeLabel(t.adhanTime)}',
                        'جماعت ${prayerTimeLabel(t.jamaatTime)}',
                      ])),
                    ),
                  ),
              ],
            );
          },
        ),
      ],
    );
  }
}
