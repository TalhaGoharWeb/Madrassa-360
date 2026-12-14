/// Bounded PostgREST reads (Wave B, PERF-C3 / PERF-H3).
///
/// PostgREST caps any single response at 1,000 rows and truncates
/// SILENTLY: a plain `.select()` over a table that grows past 1,000
/// rows returns a wrong (short) list with no error. Every list read
/// that can grow must therefore either
///   * page through with `.range()` ([fetchAllPages] — complete list,
///     bounded request size), or
///   * carry an explicit `.limit()` whose truncation is surfaced to
///     the user (hasMore), or
///   * ask the server for an exact count with zero rows returned
///     ([exactCount] — head-counts, never ID lists).
///
/// A stable `.order()` on the query is the caller's job: without one,
/// pages can overlap or skip rows between requests.
library;

import 'package:supabase_flutter/supabase_flutter.dart';

import 'network_timeout.dart';

/// Rows per page. Well under the 1,000-row PostgREST cap so a page
/// response is never itself truncated.
const pagedQueryPageSize = 500;

/// Page through [fetchPage] (inclusive `from`/`to` range) until a
/// short page arrives, returning the FULL list. A total that is an
/// exact multiple of the page size costs one extra empty request,
/// never a lost row.
///
/// [maxRows] is an explicit caller cap: paging stops at the cap, so
/// the cap itself is honest — the caller asked for at most [maxRows].
/// Each page carries [networkTimeout] so a stalled request fails
/// instead of hanging the screen forever.
///
/// Wave G (Area 3): pages were fetched strictly serially — a
/// 36,000-row history cost 72 sequential round trips. The first
/// page is still fetched alone (most lists end there, so small
/// reads keep their exact old request count); once a full first
/// page proves the list is large, further pages are fetched in
/// speculative parallel batches of [pagedQueryParallelism].
/// Order is preserved by page index, the first short page ends
/// the list, and pages past it are discarded. A speculative page
/// that errors AFTER the list already ended is ignored; an error
/// at or before the end still fails the read — completeness is
/// never faked.
const pagedQueryParallelism = 4;

Future<List<T>> fetchAllPages<T>(
  Future<List<dynamic>> Function(int from, int to) fetchPage,
  T Function(Map<String, dynamic> row) fromRow, {
  int pageSize = pagedQueryPageSize,
  int? maxRows,
}) async {
  final out = <T>[];
  var offset = 0;
  var firstPage = true;
  while (maxRows == null || out.length < maxRows) {
    // How many pages this round may speculatively request.
    final batchPages = firstPage ? 1 : pagedQueryParallelism;
    firstPage = false;
    final wants = <int>[];
    var planned = out.length;
    for (var i = 0; i < batchPages; i++) {
      final want =
          maxRows == null ? pageSize : (maxRows - planned).clamp(0, pageSize);
      if (want == 0) break;
      wants.add(want);
      planned += want;
      // A short final page (maxRows remainder) ends the list by
      // construction; never speculate past it.
      if (want < pageSize) break;
    }
    if (wants.isEmpty) break;

    final starts = <int>[];
    var start = offset;
    for (final want in wants) {
      starts.add(start);
      start += want;
    }
    // Capture errors per page instead of Future.wait's first-error
    // so a failure past the true end can be told apart from one
    // that would truncate the list.
    final results = await Future.wait([
      for (var i = 0; i < wants.length; i++)
        () async {
          try {
            final page = await fetchPage(starts[i], starts[i] + wants[i] - 1)
                .withNetworkTimeout();
            return (page: page, error: null, stack: null);
          } catch (e, st) {
            return (page: null, error: e, stack: st);
          }
        }(),
    ]);

    var ended = false;
    for (var i = 0; i < results.length; i++) {
      final r = results[i];
      if (r.error != null) {
        if (ended) break; // speculative page past the end: ignore
        Error.throwWithStackTrace(r.error!, r.stack!);
      }
      final page = r.page!;
      if (!ended) {
        out.addAll(page.map((row) => fromRow(row as Map<String, dynamic>)));
        offset += wants[i];
      }
      if (page.length < wants[i]) ended = true;
    }
    if (ended) break;
  }
  return out;
}

/// Result of a bounded list read: at most `limit` rows plus whether
/// more exist on the server (so the UI can say so honestly instead
/// of presenting a truncated list as complete).
class BoundedList<T> {
  const BoundedList(this.items, {required this.hasMore});

  final List<T> items;
  final bool hasMore;
}

/// Fetch at most [limit] rows via [fetchPage], probing one extra row
/// to learn [BoundedList.hasMore] without a second count query.
Future<BoundedList<T>> fetchBounded<T>(
  Future<List<dynamic>> Function(int from, int to) fetchPage,
  T Function(Map<String, dynamic> row) fromRow, {
  required int limit,
}) async {
  final rows = await fetchAllPages(fetchPage, fromRow, maxRows: limit + 1);
  if (rows.length > limit) {
    return BoundedList(rows.sublist(0, limit), hasMore: true);
  }
  return BoundedList(rows, hasMore: false);
}

/// Exact server-side count for [query] with ZERO rows transferred:
/// `limit(0)` returns no data, `count=exact` still reports the full
/// filtered total (the count ignores limit/range). This replaces
/// "select id, then .length" headcounts, which silently cap at
/// 1,000 (PERF-C3).
Future<int> exactCount(
  PostgrestFilterBuilder<PostgrestList> query,
) async {
  final res =
      await query.limit(0).count(CountOption.exact).withNetworkTimeout();
  return res.count;
}
