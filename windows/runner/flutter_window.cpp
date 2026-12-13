#include "flutter_window.h"

#include <flutter/standard_method_codec.h>
#include <flutter_windows.h>

#include <optional>

#include "flutter/generated_plugin_registrant.h"
#include "resource.h"

namespace {

// ── Native startup splash ───────────────────────────────────────────────
// Borderless, centered, topmost window showing resources/splash.bmp
// (embedded in Runner.rc as IDI_SPLASH_BITMAP) while the Flutter engine
// boots. Destroyed on the first rendered frame in FlutterWindow::OnCreate.
// If the bitmap resource is missing, boot proceeds without a splash.
// The 600x400 logical size is scaled by the primary monitor's DPI so
// the splash does not shrink on high-DPI displays.

constexpr wchar_t kSplashWindowClass[] = L"Madrassa360Splash";
constexpr int kSplashWidth = 600;
constexpr int kSplashHeight = 400;
// WIN-M splash watchdog: if the first Flutter frame never arrives
// (engine/Dart bootstrap hang), the topmost splash must not sit on
// screen forever with the main window hidden behind it. After this
// timeout the splash is destroyed and the main window is shown, so
// the user at least sees the app window and can close it.
constexpr UINT_PTR kSplashWatchdogTimerId = 1;
constexpr UINT kSplashWatchdogMs = 30000;

HWND g_splash_window = nullptr;
HBITMAP g_splash_bitmap = nullptr;

LRESULT CALLBACK SplashWindowProc(HWND hwnd, UINT message, WPARAM wparam,
                                  LPARAM lparam) noexcept {
  switch (message) {
    case WM_PAINT: {
      PAINTSTRUCT ps;
      HDC hdc = ::BeginPaint(hwnd, &ps);
      if (g_splash_bitmap != nullptr) {
        HDC mem_dc = ::CreateCompatibleDC(hdc);
        HGDIOBJ old = ::SelectObject(mem_dc, g_splash_bitmap);
        BITMAP bm{};
        ::GetObject(g_splash_bitmap, sizeof(bm), &bm);
        RECT client{};
        ::GetClientRect(hwnd, &client);
        ::SetStretchBltMode(hdc, HALFTONE);
        ::StretchBlt(hdc, 0, 0, client.right - client.left,
                     client.bottom - client.top, mem_dc, 0, 0, bm.bmWidth,
                     bm.bmHeight, SRCCOPY);
        ::SelectObject(mem_dc, old);
        ::DeleteDC(mem_dc);
      }
      ::EndPaint(hwnd, &ps);
      return 0;
    }
    case WM_ERASEBKGND:
      return 1;
    case WM_TIMER:
      if (wparam == kSplashWatchdogTimerId) {
        ::KillTimer(hwnd, kSplashWatchdogTimerId);
        // DestroySplash is defined below; destroy inline here and
        // reveal the main window (class/title from main.cpp).
        ::DestroyWindow(hwnd);
        HWND main_window =
            ::FindWindowW(L"FLUTTER_RUNNER_WIN32_WINDOW", L"Madrassa 360");
        if (main_window != nullptr) {
          ::ShowWindow(main_window, SW_SHOWNORMAL);
          ::SetForegroundWindow(main_window);
        }
        return 0;
      }
      break;
  }
  return ::DefWindowProc(hwnd, message, wparam, lparam);
}

void ShowSplash(HINSTANCE instance) {
  g_splash_bitmap = static_cast<HBITMAP>(::LoadImage(
      instance, MAKEINTRESOURCE(IDI_SPLASH_BITMAP), IMAGE_BITMAP, 0, 0, 0));
  if (g_splash_bitmap == nullptr) {
    return;  // No splash bitmap — boot continues without one.
  }

  WNDCLASSW wc{};
  wc.lpfnWndProc = SplashWindowProc;
  wc.hInstance = instance;
  wc.hCursor = ::LoadCursor(nullptr, IDC_ARROW);
  wc.hbrBackground =
      static_cast<HBRUSH>(::GetStockObject(BLACK_BRUSH));
  wc.lpszClassName = kSplashWindowClass;
  ::RegisterClassW(&wc);

  // Center in the primary monitor's work area at its DPI scale.
  const POINT origin{0, 0};
  HMONITOR monitor = ::MonitorFromPoint(origin, MONITOR_DEFAULTTOPRIMARY);
  MONITORINFO monitor_info{};
  monitor_info.cbSize = sizeof(MONITORINFO);
  ::GetMonitorInfo(monitor, &monitor_info);
  const RECT work = monitor_info.rcWork;
  const double scale = FlutterDesktopGetDpiForMonitor(monitor) / 96.0;
  const int width = static_cast<int>(kSplashWidth * scale);
  const int height = static_cast<int>(kSplashHeight * scale);
  const int x = work.left + ((work.right - work.left) - width) / 2;
  const int y = work.top + ((work.bottom - work.top) - height) / 2;
  g_splash_window = ::CreateWindowExW(
      WS_EX_TOPMOST | WS_EX_TOOLWINDOW, kSplashWindowClass, L"Madrassa 360",
      WS_POPUP | WS_VISIBLE, x, y, width, height, nullptr, nullptr, instance,
      nullptr);
  if (g_splash_window != nullptr) {
    ::SetTimer(g_splash_window, kSplashWatchdogTimerId, kSplashWatchdogMs,
               nullptr);
  }
}

void DestroySplash() {
  if (g_splash_window != nullptr) {
    ::KillTimer(g_splash_window, kSplashWatchdogTimerId);
    if (::IsWindow(g_splash_window)) {
      ::DestroyWindow(g_splash_window);
    }
    g_splash_window = nullptr;
  }
  if (g_splash_bitmap != nullptr) {
    ::DeleteObject(g_splash_bitmap);
    g_splash_bitmap = nullptr;
  }
}

}  // namespace

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  // Branded splash covers engine boot (first Dart frame can take seconds
  // on cold start). Destroyed in the first-frame callback below.
  ShowSplash(::GetModuleHandle(nullptr));

  RECT frame = GetClientArea();

  // The size here must match the window dimensions to avoid unnecessary surface
  // creation / destruction in the startup path.
  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  // Ensure that basic setup of the controller was successful.
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());
  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  // "madrassa360/window" channel: the Dart side reports the app's
  // effective brightness (in-app theme setting, not just the Windows
  // theme) so the native title bar always matches the app chrome.
  window_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(), "madrassa360/window",
          &flutter::StandardMethodCodec::GetInstance());
  window_channel_->SetMethodCallHandler(
      [this](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>>
                 result) {
        if (call.method_name() == "setTitleBarDark") {
          const auto* dark = std::get_if<bool>(call.arguments());
          if (dark != nullptr) {
            SetDarkTitleBar(*dark);
            result->Success();
          } else {
            result->Error("bad_args", "setTitleBarDark expects a bool");
          }
        } else {
          result->NotImplemented();
        }
      });

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    // First frame is up: drop the splash, then reveal the main window.
    DestroySplash();
    this->Show();
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::OnDestroy() {
  // Safety net: never leave the splash on screen if the engine died
  // before its first frame.
  DestroySplash();
  window_channel_ = nullptr;
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  // Give Flutter, including plugins, an opportunity to handle window messages.
  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

  switch (message) {
    case WM_FONTCHANGE:
      // WIN-L: flutter_controller_ is reset to nullptr in OnDestroy,
      // but window messages can still be delivered afterwards — the
      // unguarded dereference crashed on font-change during teardown.
      if (flutter_controller_ && flutter_controller_->engine()) {
        flutter_controller_->engine()->ReloadSystemFonts();
      }
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
