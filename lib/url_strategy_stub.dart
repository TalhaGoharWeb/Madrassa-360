/// مدرسہ 360 — ویب یو آر ایل حکمت عملی (نیٹو اسٹب)
/// URL strategy hook — native (non-web) stub.
///
/// `main.dart` conditionally imports this file on every platform
/// except web, where `url_strategy_web.dart` is used instead. Native
/// builds have no browser URL bar, so there is nothing to configure;
/// keeping the call behind a conditional import means
/// `package:flutter_web_plugins` is never compiled into the
/// Android/Windows/macOS/Linux/iOS binaries.
library;

/// No-op on native platforms. See `url_strategy_web.dart`.
void configureUrlStrategy() {}
