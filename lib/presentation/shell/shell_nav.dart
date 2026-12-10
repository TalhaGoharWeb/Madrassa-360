/// شیل نیویگیشن کی درخواست
/// Shell navigation requests — lets a screen ask the [AppShell] to switch
/// to another destination id (so the rail highlight stays in sync when a
/// hub's internal tab bar moves between destinations that each have their
/// own nav entry, e.g. the finance hub's sections).
///
/// Usage: `requestShellNav(ref, 'finance_ledger')`. The shell consumes the request
/// on the next frame and clears it; unknown ids are ignored.

import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Pending destination id for the shell to switch to, or null.
final shellNavRequestProvider = StateProvider<String?>((ref) => null);

/// Asks the shell to navigate to [destinationId].
void requestShellNav(WidgetRef ref, String destinationId) {
  ref.read(shellNavRequestProvider.notifier).state = destinationId;
}

// ─────────────────────────────────────────────────────────────────────────────
// List deep links (REG-P3-014)
// ─────────────────────────────────────────────────────────────────────────────

/// A pending "open this record" request for a list destination.
///
/// Set by the command palette (or any search surface) when the user taps
/// a DATA hit — a student, staff member, darja or fee record — and
/// consumed by the matching list screen, which pre-fills its search
/// field with [query] so the list opens filtered to the tapped record
/// instead of the unfiltered register.
///
/// [query] is the record's search key: the student roll number (exact),
/// the staff member's / fee student's name, or the darja's Urdu name.
/// The list screen clears the provider when it consumes the link, so a
/// stale link never re-applies on a later visit.
class ListDeepLink {
  const ListDeepLink({required this.destinationId, required this.query});

  /// Shell destination id the link targets (`student-list`, `staff`,
  /// `darjas`, `student_fees`).
  final String destinationId;

  /// Search text the list screen pre-fills.
  final String query;
}

/// Pending [ListDeepLink], or null when none is outstanding.
final listDeepLinkProvider = StateProvider<ListDeepLink?>((ref) => null);

/// Requests the list at [destinationId] to open filtered to [query].
/// Call before navigating to the destination (e.g. via [requestShellNav]).
void requestListDeepLink(WidgetRef ref, String destinationId, String query) {
  ref.read(listDeepLinkProvider.notifier).state =
      ListDeepLink(destinationId: destinationId, query: query);
}

// ─────────────────────────────────────────────────────────────────────────────
// Command-palette requests (REG-P4-006)
// ─────────────────────────────────────────────────────────────────────────────

/// Counter bumped whenever a screen inside the shell wants the command
/// palette opened (REG-P4-006: the principal dashboard's search entry
/// opens the palette instead of the deleted GlobalSearchPage duplicate).
/// [AppShell] watches it and opens the palette once per bump.
final shellPaletteRequestProvider = StateProvider<int>((ref) => 0);

/// Asks the shell to open the command palette.
void requestShellPalette(WidgetRef ref) {
  ref.read(shellPaletteRequestProvider.notifier).state++;
}
