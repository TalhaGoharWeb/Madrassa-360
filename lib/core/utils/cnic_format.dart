/// شناختی کارڈ نمبر — CNIC / B-form number helpers (phase 14d).
///
/// Pakistani CNIC and B-form numbers are 13 digits, conventionally
/// written 5-7-1 (`35202-1234567-1`). Registers also carry legacy
/// numbers in other shapes, so validation is deliberately loose:
/// empty is always fine (the fields are optional), a 13-digit value
/// is formatted, and anything else is stored exactly as entered —
/// legacy data is never rejected or rewritten.
library;

import 'package:flutter/services.dart';

/// ASCII digits of [raw] (Urdu/Arabic-Indic digits converted, every
/// other character dropped).
String cnicDigits(String raw) {
  final buf = StringBuffer();
  for (final rune in raw.runes) {
    if (rune >= 0x30 && rune <= 0x39) {
      buf.writeCharCode(rune);
    } else if (rune >= 0x06F0 && rune <= 0x06F9) {
      buf.writeCharCode(0x30 + rune - 0x06F0);
    } else if (rune >= 0x0660 && rune <= 0x0669) {
      buf.writeCharCode(0x30 + rune - 0x0660);
    }
  }
  return buf.toString();
}

/// Formats a 13-digit CNIC/B-form as `35202-1234567-1`. Any other
/// value is returned trimmed, exactly as entered (legacy numbers
/// keep their shape). Null/empty → null.
String? formatCnic(String? raw) {
  if (raw == null) return null;
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return null;
  final digits = cnicDigits(trimmed);
  if (digits.length != 13) return trimmed;
  return '${digits.substring(0, 5)}-${digits.substring(5, 12)}-'
      '${digits.substring(12)}';
}

/// True when [raw] is empty or a well-shaped 13-digit number.
/// Used for NEW entries only — an unchanged legacy value in the edit
/// form is never blocked (see [cnicValidator]).
bool isValidCnicShape(String? raw) {
  if (raw == null || raw.trim().isEmpty) return true;
  return cnicDigits(raw).length == 13;
}

/// Form validator for CNIC/B-form fields. [initial] is the value the
/// form opened with: if the user leaves a legacy (non-13-digit)
/// number untouched it stays valid; a newly typed number must be
/// 13 digits.
String? cnicValidator(String? value, {String? initial}) {
  if (value == null || value.trim().isEmpty) return null;
  if (initial != null && value.trim() == initial.trim()) return null;
  if (!isValidCnicShape(value)) {
    return 'شناختی کارڈ نمبر 13 ہندسوں کا ہونا چاہیے';
  }
  return null;
}

/// Live input formatter: digits only (Urdu digits converted), dashes
/// inserted at the 5-7-1 positions as the user types, capped at 13
/// digits. Pasting a dashed number re-formats cleanly.
class CnicInputFormatter extends TextInputFormatter {
  const CnicInputFormatter();

  @override
  TextEditingValue formatEditUpdate(
    TextEditingValue oldValue,
    TextEditingValue newValue,
  ) {
    var digits = cnicDigits(newValue.text);
    if (digits.length > 13) digits = digits.substring(0, 13);
    final buf = StringBuffer();
    for (var i = 0; i < digits.length; i++) {
      if (i == 5 || i == 12) buf.write('-');
      buf.write(digits[i]);
    }
    final text = buf.toString();
    return TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
  }
}
