#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>

#include <algorithm>

#include "flutter_window.h"
#include "utils.h"

namespace {

// Brings back the copy already running for this user, such as one waiting
// in the tray when the shortcut is opened again, so that two processes
// never share the database and the downloads; one started at sign-in leaves
// it where it is. Returns whether one runs. A separate MELONBANG_DATA_DIR
// keeps its own data, and may run beside it.
bool ActivateRunningCopy(bool bring_forward) {
  if (::GetEnvironmentVariableW(L"MELONBANG_DATA_DIR", nullptr, 0) > 0) {
    return false;
  }
  // Held until this process exits; the system releases it even on a crash.
  HANDLE mutex =
      ::CreateMutexW(nullptr, TRUE, L"Local\\org.melonbang.melonbang");
  const DWORD error = ::GetLastError();
  if (!mutex && error == ERROR_ACCESS_DENIED) {
    // The other copy runs as administrator: Windows lets this one neither
    // wait for it nor bring its window back.
    if (bring_forward) {
      ::MessageBoxW(
          nullptr,
          L"MelonBanG 已经以管理员身份打开，请在任务栏里找到它。",
          L"MelonBanG", MB_ICONINFORMATION);
    }
    return true;
  }
  if (error != ERROR_ALREADY_EXISTS) return false;
  if (HWND window =
          ::FindWindowW(L"FLUTTER_RUNNER_WIN32_WINDOW", L"MelonBanG")) {
    if (bring_forward) {
      ::ShowWindow(window, ::IsIconic(window) ? SW_RESTORE : SW_SHOW);
      ::SetForegroundWindow(window);
    }
    return true;
  }
  // No window means the other copy is past closing it and still shutting its
  // services down; start once it has gone rather than doing nothing.
  const DWORD waited = ::WaitForSingleObject(mutex, 30000);
  return waited != WAIT_OBJECT_0 && waited != WAIT_ABANDONED;
}

}  // namespace

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  // Attach to console when present (e.g., 'flutter run') or create a
  // new console when running with a debugger.
  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }

  std::vector<std::string> command_line_arguments =
      GetCommandLineArguments();
  // Started by the Run key at sign-in: Dart shows the window if it is needed.
  const bool at_login =
      std::find(command_line_arguments.begin(), command_line_arguments.end(),
                "--autostart") != command_line_arguments.end();

  if (ActivateRunningCopy(!at_login)) {
    return EXIT_SUCCESS;
  }

  // Initialize COM, so that it is available for use in the library and/or
  // plugins.
  ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);

  flutter::DartProject project(L"data");
  // Impeller's OpenGL ES renderer draws every frame into a full-window 4x
  // MSAA target: on a 4K screen fullscreen takes about 100 ms a frame (Skia
  // about 1 ms), and video plays at a few frames a second
  // (flutter/flutter#197444). Back to the default once that is fixed.
  project.set_impeller_switch(flutter::ImpellerSwitch::Disabled);

  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  FlutterWindow window(project, /*show_on_first_frame=*/!at_login);
  // Create at the app's final logical size, centered on the primary work area,
  // so Flutter builds its initial GPU swapchain once without a startup resize.
  // Below the 44 px title bar and inside the hidden title bar's invisible
  // resize borders (about 7 px at the sides and bottom), the player's video
  // area is then 16:9. A smaller work area shrinks it in proportion.
  constexpr int kWidth = 1360;
  constexpr int kHeight = 808;
  int width = kWidth;
  int height = kHeight;
  RECT work{};
  int origin_x = 10;
  int origin_y = 10;
  if (::SystemParametersInfoW(SPI_GETWORKAREA, 0, &work, 0)) {
    HMONITOR monitor =
        ::MonitorFromPoint({work.left, work.top}, MONITOR_DEFAULTTOPRIMARY);
    UINT dpi = FlutterDesktopGetDpiForMonitor(monitor);
    double scale = dpi > 0 ? dpi / 96.0 : 1.0;
    int work_w = static_cast<int>((work.right - work.left) / scale);
    int work_h = static_cast<int>((work.bottom - work.top) / scale);
    double fit = (std::min)({1.0, static_cast<double>(work_w) / kWidth,
                             static_cast<double>(work_h) / kHeight});
    width = static_cast<int>(kWidth * fit);
    height = static_cast<int>(kHeight * fit);
    int left = static_cast<int>(work.left / scale);
    int top = static_cast<int>(work.top / scale);
    origin_x = left + (work_w - width) / 2;
    origin_y = top + (work_h - height) / 2;
  }
  Win32Window::Point origin(origin_x, origin_y);
  Win32Window::Size size(width, height);
  if (!window.Create(L"MelonBanG", origin, size)) {
    return EXIT_FAILURE;
  }
  window.SetQuitOnClose(true);

  ::MSG msg;
  while (::GetMessage(&msg, nullptr, 0, 0)) {
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }

  ::CoUninitialize();
  return EXIT_SUCCESS;
}
