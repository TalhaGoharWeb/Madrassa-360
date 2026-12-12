#include "win32_window.h"

#include <dwmapi.h>
#include <flutter_windows.h>

#include <algorithm>
#include <cwchar>

#include "resource.h"

namespace {

/// Window attribute that enables dark mode window decorations.
///
/// Redefined in case the developer's machine has a Windows SDK older than
/// version 10.0.22000.0.
/// See: https://docs.microsoft.com/windows/win32/api/dwmapi/ne-dwmapi-dwmwindowattribute
#ifndef DWMWA_USE_IMMERSIVE_DARK_MODE
#define DWMWA_USE_IMMERSIVE_DARK_MODE 20
#endif

constexpr const wchar_t kWindowClassName[] = L"FLUTTER_RUNNER_WIN32_WINDOW";

/// Registry key for app theme preference.
///
/// A value of 0 indicates apps should use dark mode. A non-zero or missing
/// value indicates apps should use light mode.
constexpr const wchar_t kGetPreferredBrightnessRegKey[] =
  L"Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize";
constexpr const wchar_t kGetPreferredBrightnessRegValue[] = L"AppsUseLightTheme";

/// Registry key holding the saved window placement (per user).
constexpr const wchar_t kWindowStateRegKey[] =
    L"Software\\Madrassa 360\\WindowState";

/// Minimum window size in logical pixels. Below this the desktop layout
/// (rail + content, Nastaleeq line height 2.0) stops being usable; the
/// shell itself adapts down to phone widths, so this is a usability
/// floor, not a layout requirement. 640 wide also allows snap-to-half
/// on a 1280px-wide display.
constexpr int kMinWindowWidth = 640;
constexpr int kMinWindowHeight = 560;

// The number of Win32Window objects that currently exist.
static int g_active_window_count = 0;

using EnableNonClientDpiScaling = BOOL __stdcall(HWND hwnd);
using GetDpiForWindowFn = UINT __stdcall(HWND hwnd);

// Scale helper to convert logical scaler values to physical using passed in
// scale factor
int Scale(int source, double scale_factor) {
  return static_cast<int>(source * scale_factor);
}

// Dynamically loads the |EnableNonClientDpiScaling| from the User32 module.
// This API is only needed for PerMonitor V1 awareness mode.
void EnableFullDpiSupportIfAvailable(HWND hwnd) {
  HMODULE user32_module = LoadLibraryA("User32.dll");
  if (!user32_module) {
    return;
  }
  auto enable_non_client_dpi_scaling =
      reinterpret_cast<EnableNonClientDpiScaling*>(
          GetProcAddress(user32_module, "EnableNonClientDpiScaling"));
  if (enable_non_client_dpi_scaling != nullptr) {
    enable_non_client_dpi_scaling(hwnd);
  }
  FreeLibrary(user32_module);
}

// DPI of the monitor the window is currently on. GetDpiForWindow is
// Windows 10 1607+; loaded dynamically so the runner still starts on
// older SDKs/targets. Falls back to 96 (100%).
UINT DpiForWindow(HWND hwnd) {
  HMODULE user32_module = LoadLibraryA("User32.dll");
  if (!user32_module) {
    return 96;
  }
  auto get_dpi_for_window = reinterpret_cast<GetDpiForWindowFn*>(
      GetProcAddress(user32_module, "GetDpiForWindow"));
  UINT dpi = get_dpi_for_window != nullptr ? get_dpi_for_window(hwnd) : 96;
  FreeLibrary(user32_module);
  return dpi == 0 ? 96 : dpi;
}

// Reads one DWORD value from the window-state key. Returns false when
// the key/value does not exist or has the wrong type.
bool ReadStateValue(HKEY key, const wchar_t* name, DWORD* value) {
  DWORD size = sizeof(DWORD);
  DWORD type = 0;
  LSTATUS result = RegQueryValueExW(key, name, nullptr, &type,
                                    reinterpret_cast<LPBYTE>(value), &size);
  return result == ERROR_SUCCESS && type == REG_DWORD;
}

// Loads the placement saved by a previous run. Returns false when there
// is no usable saved placement (first run, corrupt values, or a rect
// that no longer intersects any monitor — e.g. the external display it
// was on has been unplugged).
bool LoadSavedPlacement(RECT* rect, bool* maximized) {
  HKEY key = nullptr;
  if (RegOpenKeyExW(HKEY_CURRENT_USER, kWindowStateRegKey, 0, KEY_READ,
                    &key) != ERROR_SUCCESS) {
    return false;
  }
  DWORD left = 0, top = 0, right = 0, bottom = 0, max_flag = 0;
  bool ok = ReadStateValue(key, L"Left", &left) &&
            ReadStateValue(key, L"Top", &top) &&
            ReadStateValue(key, L"Right", &right) &&
            ReadStateValue(key, L"Bottom", &bottom) &&
            ReadStateValue(key, L"Maximized", &max_flag);
  RegCloseKey(key);
  if (!ok) {
    return false;
  }
  RECT saved{static_cast<LONG>(left), static_cast<LONG>(top),
             static_cast<LONG>(right), static_cast<LONG>(bottom)};
  const LONG width = saved.right - saved.left;
  const LONG height = saved.bottom - saved.top;
  // Reject degenerate rects; the minimum-size handler would fight them.
  if (width < 320 || height < 240) {
    return false;
  }
  // The rect must still land on a connected monitor.
  if (MonitorFromRect(&saved, MONITOR_DEFAULTTONULL) == nullptr) {
    return false;
  }
  *rect = saved;
  *maximized = max_flag != 0;
  return true;
}

}  // namespace

// Manages the Win32Window's window class registration.
class WindowClassRegistrar {
 public:
  ~WindowClassRegistrar() = default;

  // Returns the singleton registrar instance.
  static WindowClassRegistrar* GetInstance() {
    if (!instance_) {
      instance_ = new WindowClassRegistrar();
    }
    return instance_;
  }

  // Returns the name of the window class, registering the class if it hasn't
  // previously been registered.
  const wchar_t* GetWindowClass();

  // Unregisters the window class. Should only be called if there are no
  // instances of the window.
  void UnregisterWindowClass();

 private:
  WindowClassRegistrar() = default;

  static WindowClassRegistrar* instance_;

  bool class_registered_ = false;
};

WindowClassRegistrar* WindowClassRegistrar::instance_ = nullptr;

const wchar_t* WindowClassRegistrar::GetWindowClass() {
  if (!class_registered_) {
    WNDCLASS window_class{};
    window_class.hCursor = LoadCursor(nullptr, IDC_ARROW);
    window_class.lpszClassName = kWindowClassName;
    window_class.style = CS_HREDRAW | CS_VREDRAW;
    window_class.cbClsExtra = 0;
    window_class.cbWndExtra = 0;
    window_class.hInstance = GetModuleHandle(nullptr);
    window_class.hIcon =
        LoadIcon(window_class.hInstance, MAKEINTRESOURCE(IDI_APP_ICON));
    window_class.hbrBackground = 0;
    window_class.lpszMenuName = nullptr;
    window_class.lpfnWndProc = Win32Window::WndProc;
    RegisterClass(&window_class);
    class_registered_ = true;
  }
  return kWindowClassName;
}

void WindowClassRegistrar::UnregisterWindowClass() {
  UnregisterClass(kWindowClassName, nullptr);
  class_registered_ = false;
}

Win32Window::Win32Window() {
  ++g_active_window_count;
}

Win32Window::~Win32Window() {
  --g_active_window_count;
  Destroy();
}

bool Win32Window::Create(const std::wstring& title,
                         const Point& origin,
                         const Size& size) {
  Destroy();

  const wchar_t* window_class =
      WindowClassRegistrar::GetInstance()->GetWindowClass();

  const POINT target_point = {static_cast<LONG>(origin.x),
                              static_cast<LONG>(origin.y)};
  HMONITOR monitor = MonitorFromPoint(target_point, MONITOR_DEFAULTTONEAREST);
  UINT dpi = FlutterDesktopGetDpiForMonitor(monitor);
  double scale_factor = dpi / 96.0;

  // Default placement: requested logical size, clamped to the monitor
  // work area, centered in it. (The stock template pinned the window to
  // the top-left corner at (10, 10).)
  MONITORINFO monitor_info{};
  monitor_info.cbSize = sizeof(MONITORINFO);
  GetMonitorInfo(monitor, &monitor_info);
  const RECT work = monitor_info.rcWork;
  const int work_width = work.right - work.left;
  const int work_height = work.bottom - work.top;
  int width = std::min(Scale(static_cast<int>(size.width), scale_factor),
                       work_width);
  int height = std::min(Scale(static_cast<int>(size.height), scale_factor),
                        work_height);
  int x = work.left + (work_width - width) / 2;
  int y = work.top + (work_height - height) / 2;
  start_maximized_ = false;

  // A placement saved by a previous run wins over the default, as long
  // as it is still on a connected monitor.
  RECT saved{};
  bool saved_maximized = false;
  if (LoadSavedPlacement(&saved, &saved_maximized)) {
    x = saved.left;
    y = saved.top;
    width = saved.right - saved.left;
    height = saved.bottom - saved.top;
    start_maximized_ = saved_maximized;
  }

  HWND window = CreateWindow(window_class, title.c_str(),
                             WS_OVERLAPPEDWINDOW, x, y, width, height,
                             nullptr, nullptr, GetModuleHandle(nullptr),
                             this);

  if (!window) {
    return false;
  }

  UpdateTheme(window);

  return OnCreate();
}

bool Win32Window::Show() {
  return ShowWindow(window_handle_,
                    start_maximized_ ? SW_SHOWMAXIMIZED : SW_SHOWNORMAL);
}

void Win32Window::SetDarkTitleBar(bool dark) {
  title_bar_dark_override_ = true;
  title_bar_dark_ = dark;
  if (window_handle_ != nullptr) {
    BOOL enable_dark_mode = dark ? TRUE : FALSE;
    DwmSetWindowAttribute(window_handle_, DWMWA_USE_IMMERSIVE_DARK_MODE,
                          &enable_dark_mode, sizeof(enable_dark_mode));
  }
}

// static
LRESULT CALLBACK Win32Window::WndProc(HWND const window,
                                      UINT const message,
                                      WPARAM const wparam,
                                      LPARAM const lparam) noexcept {
  if (message == WM_NCCREATE) {
    auto window_struct = reinterpret_cast<CREATESTRUCT*>(lparam);
    SetWindowLongPtr(window, GWLP_USERDATA,
                     reinterpret_cast<LONG_PTR>(window_struct->lpCreateParams));

    auto that = static_cast<Win32Window*>(window_struct->lpCreateParams);
    EnableFullDpiSupportIfAvailable(window);
    that->window_handle_ = window;
  } else if (Win32Window* that = GetThisFromHandle(window)) {
    return that->MessageHandler(window, message, wparam, lparam);
  }

  return DefWindowProc(window, message, wparam, lparam);
}

LRESULT
Win32Window::MessageHandler(HWND hwnd,
                            UINT const message,
                            WPARAM const wparam,
                            LPARAM const lparam) noexcept {
  switch (message) {
    case WM_DESTROY:
      // Persist placement while the handle is still valid.
      SavePlacement();
      window_handle_ = nullptr;
      Destroy();
      if (quit_on_close_) {
        PostQuitMessage(0);
      }
      return 0;

    case WM_GETMINMAXINFO: {
      // Usability floor: never let the window shrink below the size the
      // desktop layout needs. Scaled by the DPI of the monitor the
      // window is currently on.
      auto* info = reinterpret_cast<MINMAXINFO*>(lparam);
      const double scale_factor = DpiForWindow(hwnd) / 96.0;
      info->ptMinTrackSize.x = Scale(kMinWindowWidth, scale_factor);
      info->ptMinTrackSize.y = Scale(kMinWindowHeight, scale_factor);
      return 0;
    }

    case WM_DPICHANGED: {
      auto newRectSize = reinterpret_cast<RECT*>(lparam);
      LONG newWidth = newRectSize->right - newRectSize->left;
      LONG newHeight = newRectSize->bottom - newRectSize->top;

      SetWindowPos(hwnd, nullptr, newRectSize->left, newRectSize->top, newWidth,
                   newHeight, SWP_NOZORDER | SWP_NOACTIVATE);

      return 0;
    }
    case WM_SIZE: {
      RECT rect = GetClientArea();
      if (child_content_ != nullptr) {
        // Size and position the child window.
        MoveWindow(child_content_, rect.left, rect.top, rect.right - rect.left,
                   rect.bottom - rect.top, TRUE);
      }
      return 0;
    }

    case WM_ACTIVATE:
      if (child_content_ != nullptr) {
        SetFocus(child_content_);
      }
      return 0;

    case WM_DWMCOLORIZATIONCOLORCHANGED:
      UpdateTheme(hwnd);
      return 0;

    case WM_SETTINGCHANGE:
      // Windows light/dark theme toggle while the app is running.
      if (lparam != 0 &&
          std::wcscmp(reinterpret_cast<const wchar_t*>(lparam),
                      L"ImmersiveColorSet") == 0) {
        UpdateTheme(hwnd);
      }
      return 0;
  }

  return DefWindowProc(window_handle_, message, wparam, lparam);
}

void Win32Window::Destroy() {
  OnDestroy();

  if (window_handle_) {
    DestroyWindow(window_handle_);
    window_handle_ = nullptr;
  }
  if (g_active_window_count == 0) {
    WindowClassRegistrar::GetInstance()->UnregisterWindowClass();
  }
}

Win32Window* Win32Window::GetThisFromHandle(HWND const window) noexcept {
  return reinterpret_cast<Win32Window*>(
      GetWindowLongPtr(window, GWLP_USERDATA));
}

void Win32Window::SetChildContent(HWND content) {
  child_content_ = content;
  SetParent(content, window_handle_);
  RECT frame = GetClientArea();

  MoveWindow(content, frame.left, frame.top, frame.right - frame.left,
             frame.bottom - frame.top, true);

  SetFocus(child_content_);
}

RECT Win32Window::GetClientArea() {
  RECT frame;
  GetClientRect(window_handle_, &frame);
  return frame;
}

HWND Win32Window::GetHandle() {
  return window_handle_;
}

void Win32Window::SetQuitOnClose(bool quit_on_close) {
  quit_on_close_ = quit_on_close;
}

bool Win32Window::OnCreate() {
  // No-op; provided for subclasses.
  return true;
}

void Win32Window::OnDestroy() {
  // No-op; provided for subclasses.
}

void Win32Window::SavePlacement() {
  if (window_handle_ == nullptr) {
    return;
  }
  WINDOWPLACEMENT placement{};
  placement.length = sizeof(WINDOWPLACEMENT);
  if (!GetWindowPlacement(window_handle_, &placement)) {
    return;
  }
  HKEY key = nullptr;
  if (RegCreateKeyExW(HKEY_CURRENT_USER, kWindowStateRegKey, 0, nullptr,
                      REG_OPTION_NON_VOLATILE, KEY_WRITE, nullptr, &key,
                      nullptr) != ERROR_SUCCESS) {
    return;
  }
  const RECT rect = placement.rcNormalPosition;
  const DWORD maximized =
      placement.showCmd == SW_SHOWMAXIMIZED ? 1 : 0;
  const struct {
    const wchar_t* name;
    DWORD value;
  } values[] = {
      {L"Left", static_cast<DWORD>(rect.left)},
      {L"Top", static_cast<DWORD>(rect.top)},
      {L"Right", static_cast<DWORD>(rect.right)},
      {L"Bottom", static_cast<DWORD>(rect.bottom)},
      {L"Maximized", maximized},
  };
  for (const auto& entry : values) {
    RegSetValueExW(key, entry.name, 0, REG_DWORD,
                   reinterpret_cast<const BYTE*>(&entry.value),
                   sizeof(DWORD));
  }
  RegCloseKey(key);
}

void Win32Window::UpdateTheme(HWND const window) {
  // The app's explicit brightness (in-app theme setting) wins over the
  // Windows system theme.
  if (title_bar_dark_override_) {
    BOOL enable_dark_mode = title_bar_dark_ ? TRUE : FALSE;
    DwmSetWindowAttribute(window, DWMWA_USE_IMMERSIVE_DARK_MODE,
                          &enable_dark_mode, sizeof(enable_dark_mode));
    return;
  }

  DWORD light_mode;
  DWORD light_mode_size = sizeof(light_mode);
  LSTATUS result = RegGetValue(HKEY_CURRENT_USER, kGetPreferredBrightnessRegKey,
                               kGetPreferredBrightnessRegValue,
                               RRF_RT_REG_DWORD, nullptr, &light_mode,
                               &light_mode_size);

  if (result == ERROR_SUCCESS) {
    BOOL enable_dark_mode = light_mode == 0;
    DwmSetWindowAttribute(window, DWMWA_USE_IMMERSIVE_DARK_MODE,
                          &enable_dark_mode, sizeof(enable_dark_mode));
  }
}
