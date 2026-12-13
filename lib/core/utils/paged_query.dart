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
Future<List<T>> fetchAllPages<T>(
  Future<List<dynamic>> Function(int from, int to) fetchPage,
  T Function(Map<String, dynamic> row) fromRow, {
  int pageSize = pagedQueryPageSize,
  int? maxRows,
}) async {
  final out = <T>[];
  var offset = 0;
  while (maxRows == null || out.length < maxRows) {
    final want =
        maxRows == null ? pageSize : (maxRows - out.length).clamp(0, pageSize);
    if (want == 0) break;
    final page =
        await fetchPage(offset, offset + want - 1).withNetworkTimeout();
    out.addAll(page.map((r) => fromRow(r as Map<String, dynamic>)));
    if (page.length < want) break;
    offset += want;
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
