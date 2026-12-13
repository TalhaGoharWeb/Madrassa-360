/// کتب خانہ ماڈل
/// LibraryBook and BookIssue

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
        id: j['id'] as String?,
        tenantId: (j['tenant_id'] ?? j['madrasa_id'] ?? '') as String,
        madrasaId: j['madrasa_id'] as String?,
        title: j['title'] as String? ?? '',
        author: j['author'] as String?,
        subject: j['subject'] as String?,
        isbn: j['isbn'] as String?,
        shelf: j['shelf'] as String?,
        totalCopies: j['total_copies'] as int? ?? 1,
        availableCopies: j['available_copies'] as int? ?? 1,
        status: BookStatus.values.firstWhere(
            (s) => s.name == (j['status'] as String? ?? 'available'),
            orElse: () => BookStatus.available),
        addedAt: j['added_at'] != null
            ? DateTime.tryParse(j['added_at'] as String)
            : null,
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
  final double? fine;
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
    this.fine,
    this.isReturned = false,
  });

  factory BookIssue.fromJson(Map<String, dynamic> j) => BookIssue(
        id: j['id'] as String?,
        tenantId: (j['tenant_id'] ?? j['madrasa_id'] ?? '') as String,
        madrasaId: j['madrasa_id'] as String?,
        bookId: j['book_id'] as String,
        bookTitle: j['book_title'] as String? ?? '',
        borrowerId: j['borrower_id'] as String,
        borrowerName: j['borrower_name'] as String? ?? '',
        borrowerType: j['borrower_type'] as String? ?? 'student',
        issuedAt: DateTime.parse(j['issued_at'] as String),
        dueAt: DateTime.parse(j['due_at'] as String),
        returnedAt: j['returned_at'] != null
            ? DateTime.tryParse(j['returned_at'] as String)
            : null,
        fine: (j['fine'] as num?)?.toDouble(),
        isReturned: j['is_returned'] as bool? ?? false,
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

/// Suggested fine: [perDayRupees] × overdue days (pure).
double suggestedFine(BookIssue issue, DateTime now,
        {double perDayRupees = 10}) =>
    issue.overdueDays(now) * perDayRupees;
