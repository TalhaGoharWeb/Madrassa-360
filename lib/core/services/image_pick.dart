/// محفوظ تصویر انتخاب
/// Safe gallery image picking (phase 9 desktop audit).
///
/// `image_picker` has implementations for Android, iOS, web, macOS,
/// Linux and Windows (the Windows/Linux ones open a file dialog via
/// file_selector), so picking works on desktop too. What was NOT safe:
/// all five call sites awaited `pickImage` with no try/catch, so any
/// platform error (MissingPluginException on an unregistered platform,
/// a picker already active, a denied permission) became an unhandled
/// async error — a dead-feeling button at best, the crash screen at
/// worst. This helper is the single guarded entry point: it returns
/// null on cancel AND on failure, and tells the user honestly when
/// picking failed instead of doing nothing.
library;

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

import '../design/m360_feedback.dart';
import '../observability/app_logger.dart';

/// Picks one gallery image. Returns null when the user cancels or when
/// picking fails (with an honest Urdu error snackbar in the failure
/// case). Never throws.
Future<XFile?> pickGalleryImage(
  BuildContext context, {
  int imageQuality = 70,
  // Deep audit PERF-Low: 4 of 5 call sites passed no maxWidth, so a
  // full-resolution phone photo was decoded/uploaded for an avatar.
  // 1600px is ample for every use here (logo overrides to 1024);
  // callers may still pass a smaller bound.
  double maxWidth = 1600,
  ImagePicker? picker,
}) async {
  try {
    return await (picker ?? ImagePicker()).pickImage(
      source: ImageSource.gallery,
      imageQuality: imageQuality,
      maxWidth: maxWidth,
      maxHeight: maxWidth,
    );
  } catch (e) {
    AppLogger().warning('pickGalleryImage failed', error: e);
    if (context.mounted) {
      showM360SnackBar(
        context,
        'تصویر منتخب نہیں ہو سکی — دوبارہ کوشش کریں',
        isError: true,
      );
    }
    return null;
  }
}
