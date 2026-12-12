/// فائل پڑھنا — CSV / Excel (Phase 13d bulk import).
///
/// Parses a picked `.csv` or `.xlsx` file into a plain string table:
/// first row = headers, the rest = data rows. CSV is hand-rolled
/// (RFC 4180 quoting, BOM, `,`/`;`/tab delimiter sniffing) so no new
/// dependency is needed; XLSX uses the already-bundled pure-Dart
/// `excel` package (MIT, also the reports exporter). Every failure
/// surfaces as an [ImportParseException] with an honest Urdu message
/// — a malformed file must never crash the import screen or, worse,
/// silently import garbage.
library;

import 'dart:convert';

import 'package:excel/excel.dart';

/// Hard cap on data rows per import (phase 13d). Above this the file
/// is rejected whole with a clear message — never partially read.
const int kMaxImportRows = 2000;

/// A parsed spreadsheet: [headers] from the first row, [rows] below
/// it. Every row is padded/truncated to the header width so column
/// indexes are always safe. Fully-empty rows are dropped, but each
/// kept row remembers its 1-based spreadsheet row number in
/// [rowNumbers] so error reports point at the real line in the file.
class ParsedTable {
  const ParsedTable({
    required this.fileName,
    required this.headers,
    required this.rows,
    required this.rowNumbers,
  });

  final String fileName;
  final List<String> headers;
  final List<List<String>> rows;

  /// Spreadsheet row number (header = 1) for each entry in [rows].
  final List<int> rowNumbers;

  int get rowCount => rows.length;
  int get columnCount => headers.length;
}

/// Parse failure with a user-facing Urdu message.
class ImportParseException implements Exception {
  const ImportParseException(this.messageUrdu);
  final String messageUrdu;
  @override
  String toString() => 'ImportParseException: $messageUrdu';
}

/// Parses [bytes] according to [fileName]'s extension (`.csv` /
/// `.xlsx`). Throws [ImportParseException] on anything unusable.
ParsedTable parseTabularFile(String fileName, List<int> bytes) {
  final lower = fileName.toLowerCase();
  final List<List<String>> grid;
  if (lower.endsWith('.csv') || lower.endsWith('.txt')) {
    grid = _parseCsv(bytes);
  } else if (lower.endsWith('.xlsx')) {
    grid = _parseXlsx(bytes);
  } else {
    throw const ImportParseException(
        'صرف CSV یا Excel (.xlsx) فائل منتخب کریں');
  }
  return _toTable(fileName, grid);
}

ParsedTable _toTable(String fileName, List<List<String>> grid) {
  // Drop leading fully-empty rows (Excel files often start with one).
  var start = 0;
  while (start < grid.length && grid[start].every((c) => c.trim().isEmpty)) {
    start++;
  }
  if (start >= grid.length) {
    throw const ImportParseException('فائل خالی ہے — کوئی قطار نہیں ملی');
  }
  final headers = grid[start].map((h) => h.trim()).toList();
  // Trailing empty header columns are spreadsheet noise, not data.
  while (headers.isNotEmpty && headers.last.isEmpty) {
    headers.removeLast();
  }
  if (headers.isEmpty || headers.every((h) => h.isEmpty)) {
    throw const ImportParseException(
        'پہلی قطار میں کالموں کے نام (header) نہیں ملے');
  }
  final width = headers.length;
  final rows = <List<String>>[];
  final rowNumbers = <int>[];
  for (var i = start + 1; i < grid.length; i++) {
    final raw = grid[i];
    if (raw.every((c) => c.trim().isEmpty)) continue;
    rows.add([
      for (var c = 0; c < width; c++) c < raw.length ? raw[c].trim() : '',
    ]);
    rowNumbers.add(i + 1); // spreadsheet rows are 1-based
  }
  if (rows.isEmpty) {
    throw const ImportParseException(
        'فائل میں صرف کالموں کے نام ہیں، کوئی ریکارڈ نہیں');
  }
  if (rows.length > kMaxImportRows) {
    throw ImportParseException(
        'فائل میں ${rows.length} قطاریں ہیں — ایک بار میں زیادہ سے زیادہ '
        '$kMaxImportRows قطاریں لائی جا سکتی ہیں۔ فائل تقسیم کر کے لائیں');
  }
  return ParsedTable(
    fileName: fileName,
    headers: headers,
    rows: rows,
    rowNumbers: rowNumbers,
  );
}

// ─────────────────────────────────────────────────────────────────
// CSV (hand-rolled, RFC 4180)
// ─────────────────────────────────────────────────────────────────

List<List<String>> _parseCsv(List<int> bytes) {
  String text;
  try {
    // utf8.decode strips a BOM itself when allowMalformed is false?
    // No — it keeps U+FEFF. Strip manually below either way.
    text = utf8.decode(bytes);
  } on FormatException {
    // Excel on Windows often saves CSV as the local ANSI codepage.
    // latin1 never throws and keeps ASCII structure intact; Urdu in
    // such a file is already lost at save time, so this only rescues
    // English-header files instead of failing the whole import.
    text = latin1.decode(bytes);
  }
  if (text.startsWith('\uFEFF')) text = text.substring(1);
  if (text.trim().isEmpty) {
    throw const ImportParseException('فائل خالی ہے — کوئی قطار نہیں ملی');
  }
  final delimiter = _sniffDelimiter(text);
  return _splitCsv(text, delimiter);
}

/// Picks the delimiter that appears most in the first non-empty line
/// (outside quotes). Pakistani Excel exports use `,`; some locales
/// use `;`; pasted register tables use tab.
String _sniffDelimiter(String text) {
  final firstLine = text
      .split(RegExp(r'\r\n|\r|\n'))
      .firstWhere((l) => l.trim().isNotEmpty, orElse: () => '');
  var inQuotes = false;
  final counts = <String, int>{',': 0, ';': 0, '\t': 0};
  for (var i = 0; i < firstLine.length; i++) {
    final ch = firstLine[i];
    if (ch == '"') {
      inQuotes = !inQuotes;
    } else if (!inQuotes && counts.containsKey(ch)) {
      counts[ch] = counts[ch]! + 1;
    }
  }
  var best = ',';
  for (final e in counts.entries) {
    if (e.value > counts[best]!) best = e.key;
  }
  return best;
}

List<List<String>> _splitCsv(String text, String delimiter) {
  final rows = <List<String>>[];
  var row = <String>[];
  final cell = StringBuffer();
  var inQuotes = false;
  var i = 0;

  void endCell() {
    row.add(cell.toString());
    cell.clear();
  }

  void endRow() {
    endCell();
    rows.add(row);
    row = <String>[];
  }

  while (i < text.length) {
    final ch = text[i];
    if (inQuotes) {
      if (ch == '"') {
        if (i + 1 < text.length && text[i + 1] == '"') {
          cell.write('"');
          i += 2;
          continue;
        }
        inQuotes = false;
        i++;
        continue;
      }
      cell.write(ch);
      i++;
      continue;
    }
    if (ch == '"' && cell.isEmpty) {
      inQuotes = true;
      i++;
    } else if (ch == delimiter) {
      endCell();
      i++;
    } else if (ch == '\r') {
      endRow();
      i += (i + 1 < text.length && text[i + 1] == '\n') ? 2 : 1;
    } else if (ch == '\n') {
      endRow();
      i++;
    } else {
      cell.write(ch);
      i++;
    }
  }
  // Last row without a trailing newline.
  if (cell.isNotEmpty || row.isNotEmpty) endRow();
  if (rows.isEmpty) {
    throw const ImportParseException('فائل پڑھی نہیں جا سکی');
  }
  return rows;
}

// ─────────────────────────────────────────────────────────────────
// XLSX (bundled `excel` package)
// ─────────────────────────────────────────────────────────────────

List<List<String>> _parseXlsx(List<int> bytes) {
  final Excel workbook;
  try {
    workbook = Excel.decodeBytes(bytes);
  } catch (_) {
    throw const ImportParseException(
        'Excel فائل پڑھی نہیں جا سکی — فائل درست .xlsx ہے؟');
  }
  if (workbook.tables.isEmpty) {
    throw const ImportParseException('Excel فائل میں کوئی شیٹ نہیں ملی');
  }
  // First sheet with any content wins; registers keep data on sheet 1.
  Sheet? sheet;
  for (final candidate in workbook.tables.values) {
    if (candidate.maxRows > 0) {
      sheet = candidate;
      break;
    }
  }
  if (sheet == null) {
    throw const ImportParseException('Excel فائل خالی ہے');
  }
  return [
    for (final row in sheet.rows)
      [for (final cell in row) _cellText(cell?.value)],
  ];
}

/// Cell → plain string. Numbers must not come out in scientific
/// notation (a phone typed as a number cell is 3001234567, not
/// 3.001234567E9) and dates become ISO `yyyy-MM-dd`.
String _cellText(CellValue? value) {
  return switch (value) {
    null => '',
    // excel's own TextSpan.toString() is the plain text (incl. children).
    TextCellValue(:final value) => value.toString(),
    IntCellValue(:final value) => '$value',
    DoubleCellValue(:final value) => _numberText(value),
    BoolCellValue(:final value) => value ? 'true' : 'false',
    DateCellValue(:final year, :final month, :final day) =>
      _isoDate(year, month, day),
    TimeCellValue() => '',
    DateTimeCellValue(
      :final year,
      :final month,
      :final day,
    ) =>
      _isoDate(year, month, day),
    FormulaCellValue(:final formula) => formula,
  };
}

String _numberText(double v) {
  if (v == v.roundToDouble() && v.abs() < 1e15) {
    return v.toInt().toString();
  }
  // Trim float noise: 30000.50 stays, 0.30000000000000004 → 0.3.
  var s = v.toStringAsFixed(4);
  s = s.replaceFirst(RegExp(r'\.?0+$'), '');
  return s;
}

String _isoDate(int y, int m, int d) => '${y.toString().padLeft(4, '0')}-'
    '${m.toString().padLeft(2, '0')}-'
    '${d.toString().padLeft(2, '0')}';
