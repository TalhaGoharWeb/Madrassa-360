#ifndef RUNNER_WIN32_WINDOW_H_
#define RUNNER_WIN32_WINDOW_H_

#include <windows.h>

#include <functional>
#include <memory>
#include <string>

// A class abstraction for a high DPI-aware Win32 Window. Intended to be
// inherited from by classes that wish to specialize with custom
// rendering and input handling
class Win32Window {
 public:
  struct Point {
    unsigned int x;
    unsigned int y;
    Point(unsigned int x, unsigned int y) : x(x), y(y) {}
  };

  struct Size {
    unsigned int width;
    unsigned int height;
    Size(unsigned int width, unsigned int height)
        : width(width), height(height) {}
  };

  Win32Window();
  virtual ~Win32Window();

  // Creates a win32 window with |title| sized |size| (logical pixels,
  // scaled for the monitor DPI). The window is centered in the work area
  // of the monitor containing |origin| (logical), unless a placement
  // saved by a previous run exists and is still visible, in which case
  // that size/position/maximized state is restored. The window is
  // invisible until |Show| is called. Returns true if the window was
  // created successfully.
  bool Create(const std::wstring& title, const Point& origin, const Size& size);

  // Show the current window. Returns true if the window was successfully shown.
  bool Show();

  // Sets the title-bar (non-client) dark mode explicitly, overriding the
  // Windows system theme. The Dart side calls this (via the
  // "madrassa360/window" method channel) whenever the app's effective
  // brightness changes, so an in-app dark theme never sits under a white
  // title bar (and vice versa).
  void SetDarkTitleBar(bool dark);

  // Release OS resources associated with window.
  void Destroy();

  // Inserts |content| into the window tree.
  void SetChildContent(HWND content);

  // Returns the backing Window handle to enable clients to set icon and other
  // window properties. Returns nullptr if the window has been destroyed.
  HWND GetHandle();

  // If true, closing this window will quit the application.
  void SetQuitOnClose(bool quit_on_close);

  // Return a RECT representing the bounds of the current client area.
  RECT GetClientArea();

 protected:
  // Processes and route salient window messages for mouse handling,
  // size change and DPI. Delegates handling of these to member overloads that
  // inheriting classes can handle.
  virtual LRESULT MessageHandler(HWND window,
                                 UINT const message,
                                 WPARAM const wparam,
                                 LPARAM const lparam) noexcept;

  // Called when CreateAndShow is called, allowing subclass window-related
  // setup. Subclasses should return false if setup fails.
  virtual bool OnCreate();

  // Called when Destroy is called.
  virtual void OnDestroy();

 private:
  friend class WindowClassRegistrar;

  // OS callback called by message pump. Handles the WM_NCCREATE message which
  // is passed when the non-client area is being created and enables automatic
  // non-client DPI scaling so that the non-client area automatically
  // responds to changes in DPI. All other messages are handled by
  // MessageHandler.
  static LRESULT CALLBACK WndProc(HWND const window,
                                  UINT const message,
                                  WPARAM const wparam,
                                  LPARAM const lparam) noexcept;

  // Retrieves a class instance pointer for |window|
  static Win32Window* GetThisFromHandle(HWND const window) noexcept;

  // Update the window frame's theme to match the system theme, unless
  // the app has set an explicit title-bar brightness.
  void UpdateTheme(HWND const window);

  // Persists the current window placement (normal rect + maximized) to
  // HKCU so the next launch restores it. Called on WM_DESTROY.
  void SavePlacement();

  bool quit_on_close_ = false;

  // True when the saved placement from a previous run was maximized;
  // Show() honours it.
  bool start_maximized_ = false;

  // Explicit title-bar brightness set by the app; when
  // |title_bar_dark_override_| is true, system-theme changes no longer
  // repaint the title bar.
  bool title_bar_dark_override_ = false;
  bool title_bar_dark_ = false;

  // window handle for top level window.
  HWND window_handle_ = nullptr;

  // window handle for hosted content.
  HWND child_content_ = nullptr;
};

#endif  // RUNNER_WIN32_WINDOW_H_
