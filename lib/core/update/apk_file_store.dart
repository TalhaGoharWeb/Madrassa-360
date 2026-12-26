/// Where a downloaded update APK is written: a temp file on native,
/// nowhere on web (in-app install is Android-only; web updates open
/// in the browser — see `update_installer.dart`).
library;

export 'apk_file_store_native.dart'
    if (dart.library.js_interop) 'apk_file_store_web.dart';
