/// دستاویز معاونین
/// Shared helpers for the document builders.

import 'package:flutter/material.dart' show Color;
import 'package:pdf/widgets.dart' as pw;

import '../pdf_kit.dart';

/// Today's date as YYYY-MM-DD.
String todayIso() {
  final n = DateTime.now();
  return '${n.year}-${n.month.toString().padLeft(2, '0')}-'
      '${n.day.toString().padLeft(2, '0')}';
}

/// ISO date for [d] (YYYY-MM-DD).
String isoOf(DateTime d) => '${d.year}-${d.month.toString().padLeft(2, '0')}-'
    '${d.day.toString().padLeft(2, '0')}';

/// «درجہ سوم — جماعت الف (ب)» style class label from report fields;
/// null when nothing is recorded (never fabricated).
String? classLabel({
  String? darjaName,
  String? className,
  String? section,
}) {
  final parts = <String>[
    if (darjaName != null && darjaName.trim().isNotEmpty) darjaName.trim(),
    if (className != null && className.trim().isNotEmpty) className.trim(),
  ];
  if (parts.isEmpty) return null;
  var label = parts.join(' — ');
  if (section != null && section.trim().isNotEmpty) {
    label = '$label (${section.trim()})';
  }
  return label;
}

/// Dashed seal placeholder box «مہر مدرسہ» for certificates/cards.
Future<pw.Widget> sealBox(PdfBuildScope s, {double size = 92}) async {
  return pw.Container(
    width: size,
    height: size,
    decoration: pw.BoxDecoration(
      border: pw.Border.all(color: PdfBuildScope.line, width: 1),
      borderRadius: pw.BorderRadius.circular(8),
    ),
    child: pw.Center(
      child: await s.u('مہر مدرسہ', size: 10, color: const Color(0xFF9E9E9E)),
    ),
  );
}

/// Signature lines + seal box row (certificates): signatures on the
/// left/centre, seal box at the right (start in RTL reading order).
Future<pw.Widget> signatureSealRow(
  PdfBuildScope s,
  List<String> labelsUr,
) async {
  return pw.Row(
    crossAxisAlignment: pw.CrossAxisAlignment.end,
    children: [
      pw.Expanded(child: await s.signatureRow(labelsUr)),
      pw.SizedBox(width: 20),
      await sealBox(s),
    ],
  );
}

/// Labeled form row: value field (left, underlined) + Urdu label (right).
///
/// A null [value] leaves the field blank for handwriting.
Future<pw.Widget> fieldRow(
  PdfBuildScope s,
  String labelUr,
  String? value,
) async {
  return pw.Padding(
    padding: const pw.EdgeInsets.only(bottom: 10),
    child: pw.Row(
      crossAxisAlignment: pw.CrossAxisAlignment.end,
      children: [
        pw.Expanded(
          flex: 3,
          child: pw.Container(
            padding: const pw.EdgeInsets.only(bottom: 3, left: 4),
            decoration: pw.BoxDecoration(
              border: pw.Border(
                bottom: pw.BorderSide(color: PdfBuildScope.line, width: 0.8),
              ),
            ),
            child: pw.Align(
              alignment: pw.Alignment.centerLeft,
              child: value == null
                  ? pw.SizedBox(height: 14)
                  : await s.auto(value, size: 11),
            ),
          ),
        ),
        pw.SizedBox(width: 10),
        pw.SizedBox(
          width: 120,
          child: pw.Align(
            alignment: pw.Alignment.centerRight,
            child: await s.u(
              '$labelUr :',
              size: 11,
              bold: true,
              color: const Color(0xFF424242),
            ),
          ),
        ),
      ],
    ),
  );
}
