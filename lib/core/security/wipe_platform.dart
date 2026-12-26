/// Storage platform for [SecureWipe]: support-directory caches and
/// quarantined database files on native; named Drift Wasm stored
/// databases on web (quarantine names are the "paths" there).
library;

export 'wipe_platform_native.dart'
    if (dart.library.js_interop) 'wipe_platform_web.dart';
