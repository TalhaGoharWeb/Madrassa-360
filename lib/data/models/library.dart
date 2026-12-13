/// کتب خانہ ماڈل
/// LibraryBook and BookIssue

import '../../core/utils/json_parse.dart';

enum BookStatus { available, issued, lost }

class LibraryBook {
  final String? id;
  final String tenantId; // multi-tenant owner (public.tenants) — required
  final String? madrasaId; // DEPRECATED: kept for Phase-8 removal
  final String title;
  final String? author;
  final String? subject;
  final String? isbn;
  final String? shelf; // الماری/خانہ (migration 076)
  final int totalCopies;
  final int availableCopies;
  final BookStatus status;
  final DateTime? addedAt;

  const LibraryBook({
    this.id,
    required this.tenantId,
    this.madrasaId,
    required this.title,
    this.author,
    this.subject,
    this.isbn,
    this.shelf,
    this.totalCopies = 1,
    this.availableCopies = 1,
    this.status = BookStatus.available,
    this.addedAt,
  });

  factory LibraryBook.fromJson(Map<String, dynamic> j) => LibraryBook(
        id: jsonStringOrNull(j['id']),
        tenantId: jsonString(j['tenant_id'] ?? j['madrasa_id']),
        madrasaId: jsonStringOrNull(j['madrasa_id']),
        title: jsonString(j['title']),
        author: jsonStringOrNull(j['author']),
        subject: jsonStringOrNull(j['subject']),
        isbn: jsonStringOrNull(j['isbn']),
        shelf: jsonStringOrNull(j['shelf']),
        totalCopies: jsonInt(j['total_copies'], 1),
        availableCopies: jsonInt(j['available_copies'], 1),
        status: BookStatus.values.firstWhere(
            (s) => s.name == jsonString(j['status'], 'available'),
            orElse: () => BookStatus.available),
        addedAt: jsonDate(j['added_at']),
      );

  Map<String, dynamic> toJson() => {
        'tenant_id': tenantId,
        'madrasa_id': madrasaId,
        'title': title,
        'author': author,
        'subject': subject,
        'isbn': isbn,
        'shelf': shelf,
        'total_copies': totalCopies,
        'available_copies': availableCopies,
        'status': status.name,
      };
}

class BookIssue {
  final String? id;
  final String tenantId; // multi-tenant owner (public.tenants) — required
  final String? madrasaId; // DEPRECATED: kept for Phase-8 removal
  final String bookId;
  final String bookTitle;
  final String borrowerId; // student or staff id
  final String borrowerName;
  final String borrowerType; // 'student' | 'staff'
  final DateTime issuedAt;
  final DateTime dueAt;
  final DateTime? returnedAt;
  final int? finePaisa;
  final bool isReturned;

  const BookIssue({
    this.id,
    required this.tenantId,
    this.madrasaId,
    required this.bookId,
    required this.bookTitle,
    required this.borrowerId,
    required this.borrowerName,
    required this.borrowerType,
    required this.issuedAt,
    required this.dueAt,
    this.returnedAt,
    this.finePaisa,
    this.isReturned = false,
  });

  double? get fine => finePaisa == null ? null : finePaisa! / 100;

  factory BookIssue.fromJson(Map<String, dynamic> j) => BookIssue(
        id: jsonStringOrNull(j['id']),
        tenantId: jsonString(j['tenant_id'] ?? j['madrasa_id']),
        madrasaId: jsonStringOrNull(j['madrasa_id']),
        bookId: jsonString(j['book_id']),
        bookTitle: jsonString(j['book_title']),
        borrowerId: jsonString(j['borrower_id']),
        borrowerName: jsonString(j['borrower_name']),
        borrowerType: jsonString(j['borrower_type'], 'student'),
        issuedAt: jsonDate(j['issued_at']) ?? DateTime.now(),
        dueAt: jsonDate(j['due_at']) ?? DateTime.now(),
        returnedAt: jsonDate(j['returned_at']),
        finePaisa: j['fine'] == null ? null : jsonPaisa(j['fine']),
        isReturned: jsonBool(j['is_returned']),
      );

  Map<String, dynamic> toJson() => {
        'tenant_id': tenantId,
        'madrasa_id': madrasaId,
        'book_id': bookId,
        'book_title': bookTitle,
        'borrower_id': borrowerId,
        'borrower_name': borrowerName,
        'borrower_type': borrowerType,
        'issued_at': issuedAt.toIso8601String(),
        'due_at': dueAt.toIso8601String(),
        'returned_at': returnedAt?.toIso8601String(),
        'fine': fine,
        'is_returned': isReturned,
      };

  bool get isOverdue => !isReturned && DateTime.now().isAfter(dueAt);

  /// Whole days past due (0 when not overdue). Pure given [now].
  int overdueDays(DateTime now) {
    if (isReturned) return 0;
    final due = DateTime(dueAt.year, dueAt.month, dueAt.day);
    final today = DateTime(now.year, now.month, now.day);
    final d = today.difference(due).inDays;
    return d > 0 ? d : 0;
  }
}

/// Derived availability (15b): total copies minus active issues.
/// The stored available_copies column drifted (return never
/// incremented it), so it is no longer written or trusted.
int availableCopiesFor(LibraryBook book, List<BookIssue> issues) {
  final active =
      issues.where((i) => i.bookId == book.id && !i.isReturned).length;
  final left = book.totalCopies - active;
  return left < 0 ? 0 : left;
}

/// Suggested fine in paisa: [perDayPaisa] × overdue days (pure).
int suggestedFinePaisa(BookIssue issue, DateTime now,
        {int perDayPaisa = 1000}) =>
    issue.overdueDays(now) * perDayPaisa;

/// Suggested fine in rupees (display only).
double suggestedFine(BookIssue issue, DateTime now,
        {double perDayRupees = 10}) =>
    suggestedFinePaisa(issue, now, perDayPaisa: (perDayRupees * 100).round()) /
    100;
