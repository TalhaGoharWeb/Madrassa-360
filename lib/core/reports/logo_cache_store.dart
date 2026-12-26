/// Offline tenant-logo cache storage: a tenant-scoped file on
/// native, a SharedPreferences entry on web (so the sign-out wipe's
/// preferences sweep clears it — no tenant logo survives sign-out).
library;

export 'logo_cache_store_native.dart'
    if (dart.library.js_interop) 'logo_cache_store_web.dart';
