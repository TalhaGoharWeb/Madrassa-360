/// والدین کو WhatsApp پیغام — muft wa.me rasta (Phase 13b).
///
/// No WhatsApp Business API, no gateway, no cost, no setup: the app
/// prepares an Urdu message and opens
/// `https://wa.me/<number>?text=<encoded>`; the ustaz/mohtamim taps
/// send inside WhatsApp. The app therefore CANNOT confirm delivery —
/// callers must stay honest («کھولا گیا» / user-marked «بھیج دیا»),
/// never claim the message was sent.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import 'money_format.dart';

/// Seam so widget tests never open a real URL.
typedef WhatsAppLauncher = Future<bool> Function(Uri uri);

Future<bool> _launchExternal(Uri uri) async {
  try {
    return await launchUrl(uri, mode: LaunchMode.externalApplication);
  } catch (_) {
    return false;
  }
}

/// The launcher used by the queue screen / profile button. Tests
/// override this provider with a fake.
final whatsAppLauncherProvider =
    Provider<WhatsAppLauncher>((ref) => _launchExternal);

/// Normalises a stored phone number to wa.me international digits
/// (no `+`, no spaces), or null when unusable so the UI can show
/// «نمبر درج نہیں» instead of opening a broken link.
///
/// Pakistani forms: `03xxxxxxxxx` → `923xxxxxxxxx`,
/// `+92…` / `0092…` → `92…`. Already-international numbers (other
/// country codes) are kept as digits. Anything with letters, or
/// shorter than 10 / longer than 15 digits after normalising, is
/// rejected.
String? normalizeWhatsAppNumber(String? raw) {
  if (raw == null) return null;
  var s = raw.trim();
  if (s.isEmpty) return null;
  // Urdu/Arabic-Indic digits sometimes get typed into the form.
  s = s.replaceAllMapped(RegExp(r'[۰-۹٠-٩]'), (m) {
    final c = m.group(0)!.codeUnitAt(0);
    final digit = c >= 0x06F0 ? c - 0x06F0 : c - 0x0660;
    return '$digit';
  });
  s = s.replaceAll(RegExp(r'[\s\-()]'), '');
  if (s.startsWith('+')) s = s.substring(1);
  if (!RegExp(r'^\d+$').hasMatch(s)) return null;
  if (s.startsWith('0092')) {
    s = '92${s.substring(4)}';
  } else if (s.startsWith('00')) {
    s = s.substring(2);
  } else if (s.startsWith('0')) {
    // Local Pakistani form 03xxxxxxxxx (11 digits).
    if (s.length != 11) return null;
    s = '92${s.substring(1)}';
  }
  if (s.length < 10 || s.length > 15) return null;
  // A Pakistani number must be 92 + 10 digits starting with 3.
  if (s.startsWith('92') && (s.length != 12 || s[2] != '3')) return null;
  return s;
}

/// wa.me link for [normalizedNumber] with [message] pre-filled.
Uri whatsAppUri(String normalizedNumber, String message) => Uri.https(
      'wa.me',
      '/$normalizedNumber',
      {'text': message},
    );

String _signOff(String? madrasaName) =>
    (madrasaName == null || madrasaName.trim().isEmpty)
        ? 'جزاکم اللہ خیرا'
        : 'جزاکم اللہ خیرا\n${madrasaName.trim()}';

/// Ghair-hazri ki ittila. [dateLabel] e.g. «ہفتہ، 12 دسمبر 2026».
String absenceMessage({
  required String studentName,
  required String dateLabel,
  String? madrasaName,

  /// Phase 13c register name (e.g. «عصر»); named only when the tenant
  /// runs more than one timing, so single-register messages are
  /// unchanged.
  String? timingLabel,
}) =>
    'السلام علیکم ورحمۃ اللہ وبرکاتہ\n'
    'آپ کے بچے $studentName آج ($dateLabel)'
    '${timingLabel == null || timingLabel.isEmpty ? '' : ' $timingLabel کی حاضری میں'}'
    ' مدرسے میں حاضر نہیں ہوئے۔ '
    'براہ کرم وجہ سے آگاہ فرمائیں۔\n'
    '${_signOff(madrasaName)}';

/// Fees ki yaad-dahani. [monthLabel] e.g. «ستمبر 2026» (oldest unpaid
/// month); [remaining] total outstanding across unpaid rows.
String feeReminderMessage({
  required String studentName,
  required double remaining,
  required String monthLabel,
  String? madrasaName,
}) =>
    'السلام علیکم ورحمۃ اللہ وبرکاتہ\n'
    'آپ کے بچے $studentName کی فیس بقایا ہے: ${formatPK(remaining)}'
    ' ($monthLabel سے)۔ براہ کرم جلد از جلد جمع کرا دیں۔\n'
    '${_signOff(madrasaName)}';

/// Overdue installment reminder (Phase 15c).
String installmentReminderMessage({
  required String studentName,
  required int seq,
  required double amountRupees,
  required String dueLabel,
  String? madrasaName,
}) =>
    'السلام علیکم ورحمۃ اللہ وبرکاتہ\n'
    'آپ کے بچے $studentName کی قسط نمبر $seq '
    '(${formatPK(amountRupees)} روپے) کی آخری تاریخ $dueLabel تھی، '
    'جو گزر چکی ہے۔ براہ کرم جلد از جلد جمع کرا دیں۔\n'
    '${_signOff(madrasaName)}';

/// Result tayyar honay ki ittila (builder ready; entry point added
/// when a published-results list exists).
String resultReadyMessage({
  required String studentName,
  required String examLabel,
  String? madrasaName,
}) =>
    'السلام علیکم ورحمۃ اللہ وبرکاتہ\n'
    'آپ کے بچے $studentName کا $examLabel کا نتیجہ تیار ہے۔ '
    'براہ کرم مدرسے سے وصول فرمائیں۔\n'
    '${_signOff(madrasaName)}';

/// Elaan walidain tak.
String announcementMessage({
  required String title,
  required String body,
  String? madrasaName,
}) =>
    'السلام علیکم ورحمۃ اللہ وبرکاتہ\n'
    '$title\n$body\n'
    '${_signOff(madrasaName)}';

/// عطیے کا شکریہ — donor ko raseed ki ittila (Phase 14b).
String donationThanksMessage({
  required String donorName,
  required double amountRupees,
  required String fundLabel,
  String? receiptNumber,
  String? madrasaName,
}) =>
    'السلام علیکم ورحمۃ اللہ وبرکاتہ\n'
    '$donorName صاحب، آپ کا $fundLabel کا عطیہ ${formatPK(amountRupees)} '
    'وصول ہو گیا ہے'
    '${receiptNumber == null || receiptNumber.isEmpty ? '' : ' (رسید نمبر: $receiptNumber)'}'
    '۔ اللہ تعالیٰ قبول فرمائے اور آپ کو اس کا بہترین بدل عطا فرمائے۔\n'
    '${_signOff(madrasaName)}';

/// گھر کا کام نہ کرنے کی یاد دہانی (Phase 14f). [dueLabel] e.g.
/// «اتوار، 14 دسمبر 2026».
String homeworkReminderMessage({
  required String studentName,
  required String subject,
  required String title,
  required String dueLabel,
  String? madrasaName,
}) =>
    'السلام علیکم ورحمۃ اللہ وبرکاتہ\n'
    'آپ کے بچے $studentName نے $subject کا گھر کا کام ($title) '
    'ابھی مکمل نہیں کیا۔ یہ کام $dueLabel تک مکمل کرنا تھا۔ '
    'براہ کرم بچے سے مکمل کرا کر بھیجیں۔\n'
    '${_signOff(madrasaName)}';

/// Raat ki roll-call mein ghair hazir — sarparast ko ittila (15b).
String hostelAbsenceMessage({
  required String studentName,
  required String dateLabel,
  String? madrasaName,
}) =>
    'السلام علیکم ورحمۃ اللہ وبرکاتہ\n'
    'آپ کے بچے $studentName $dateLabel کی رات دارالاقامہ کی حاضری میں '
    'موجود نہیں تھے۔ براہ کرم مدرسے سے رابطہ کریں۔\n'
    '${_signOff(madrasaName)}';

/// Student profile se aam guftagu ka aaghaz (user WhatsApp mein
/// mazeed likh sakta hai).
String greetingMessage({required String studentName, String? madrasaName}) =>
    'السلام علیکم ورحمۃ اللہ وبرکاتہ\n'
    'یہ پیغام $studentName کے بارے میں ہے۔\n'
    '${_signOff(madrasaName)}';
