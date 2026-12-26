/// مدرسہ 360 — ویب یو آر ایل حکمت عملی
/// URL strategy hook — web implementation.
///
/// Switches Flutter web from the default hash URLs (`/#/auth/callback`)
/// to clean path URLs (`/auth/callback`). Path URLs are required for
/// the Supabase password-recovery redirect: Supabase sends the browser
/// to `https://app.madrassa360.com/auth/callback?code=…`, and only the
/// path strategy lets the router (and `Uri.base`, which main.dart
/// inspects before Supabase clears the auth parameters) see that path.
/// The host must rewrite unknown paths to `index.html` — see
/// `web/_redirects` (Cloudflare Pages) and docs/WEB_STATUS.md.
///
/// Conditionally imported from `main.dart` (`dart.library.js_interop`)
/// so native builds compile `url_strategy_stub.dart` instead.
library;

import 'package:flutter_web_plugins/url_strategy.dart';

/// Enables path URLs. Must run before `runApp`.
void configureUrlStrategy() => usePathUrlStrategy();
