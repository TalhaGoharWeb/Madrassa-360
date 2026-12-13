#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>

#include <cwchar>

#include <app_links/app_links_plugin_c_api.h>

#include "flutter_window.h"
#include "utils.h"

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  // ── Deep-link forwarding ───────────────────────────────────────────
  // If an instance is already running, hand it the command-line link
  // (e.g. io.supabase.madrasa360://login-callback?code=… from a
  // password-reset email) and bring it to the foreground, then exit.
  // SendAppLinkToInstance (app_links plugin) returns false only when no
  // instance was found or delivery failed, in which case this process
  // becomes the instance. Without this, the single-instance guard below
  // silently dropped the link and password reset could never complete
  // while the app was open.
  if (SendAppLinkToInstance()) {
    return EXIT_SUCCESS;
  }

  // ── Single-instance guard ──────────────────────────────────────────
  // Per-user-session named mutex ("Local\"). Covers the race where two
  // launches start before either has created its window (so the
  // deep-link forwarding above found nothing): the second launch brings
  // the already-running window to the front instead of starting a
  // duplicate. Business data lives under
  // %APPDATA%\Madrassa 360\Madrassa 360\Madrassa360 (path_provider
  // support dir + app subfolder; see
  // lib/data/local/database_provider.dart) and is process-safe to share
  // across the guard because only one instance ever runs.
  HANDLE instance_mutex = ::CreateMutexW(
      nullptr, FALSE, L"Local\\Madrassa360.SingleInstance");
  if (::GetLastError() == ERROR_ALREADY_EXISTS) {
    // WIN-L deep-link race: the first instance may hold the mutex
    // before its window/app_links handler exists, so the forwarding
    // above found nothing and this launch's link would be dropped
    // when we exit. If we carry a link, retry forwarding briefly
    // while the first instance finishes starting.
    if (command_line != nullptr &&
        wcsstr(command_line, L"io.supabase.madrasa360://") != nullptr) {
      for (int attempt = 0; attempt < 20; ++attempt) {
        ::Sleep(250);
        if (SendAppLinkToInstance()) {
          ::CloseHandle(instance_mutex);
          return EXIT_SUCCESS;
        }
      }
    }
    HWND existing =
        ::FindWindowW(L"FLUTTER_RUNNER_WIN32_WINDOW", L"Madrassa 360");
    if (existing != nullptr) {
      if (::IsIconic(existing)) {
        ::ShowWindow(existing, SW_RESTORE);
      }
      ::SetForegroundWindow(existing);
    }
    ::CloseHandle(instance_mutex);
    return EXIT_SUCCESS;
  }

  // Attach to console when present (e.g., 'flutter run') or create a
  // new console when running with a debugger.
  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }

  // Initialize COM, so that it is available for use in the library and/or
  // plugins.
  ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);

  flutter::DartProject project(L"data");

  std::vector<std::string> command_line_arguments =
      GetCommandLineArguments();

  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  FlutterWindow window(project);
  // Origin only picks the monitor; Win32Window::Create centers the
  // window in its work area, or restores the placement saved by the
  // previous run. Default size 1280x720 logical (desktop rail layout).
  Win32Window::Point origin(10, 10);
  Win32Window::Size size(1280, 720);
  if (!window.Create(L"Madrassa 360", origin, size)) {
    ::CloseHandle(instance_mutex);
    return EXIT_FAILURE;
  }
  window.SetQuitOnClose(true);

  ::MSG msg;
  while (::GetMessage(&msg, nullptr, 0, 0)) {
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }

  ::CloseHandle(instance_mutex);
  ::CoUninitialize();
  return EXIT_SUCCESS;
}
