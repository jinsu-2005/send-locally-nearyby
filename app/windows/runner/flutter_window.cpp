#include "flutter_window.h"

#include <flutter/standard_method_codec.h>
#include <windows.h>

#include <optional>

#include "flutter/generated_plugin_registrant.h"

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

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
  SetupNativeChannel();
  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    this->Show();
  });

  // Flutter can complete the first frame before the "show window" callback is
  // registered. The following call ensures a frame is pending to ensure the
  // window is shown. It is a no-op if the first frame hasn't completed yet.
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::SetupNativeChannel() {
  native_channel_ =
      std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
          flutter_controller_->engine()->messenger(),
          "org.localshare.app/native",
          &flutter::StandardMethodCodec::GetInstance());

  HWND hwnd = GetHandle();
  native_channel_->SetMethodCallHandler(
      [hwnd](const flutter::MethodCall<flutter::EncodableValue>& call,
             std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result) {
        if (call.method_name() == "trimMemory") {
          ::SetProcessWorkingSetSize(::GetCurrentProcess(),
                                     static_cast<SIZE_T>(-1),
                                     static_cast<SIZE_T>(-1));
          result->Success(flutter::EncodableValue(true));
        } else if (call.method_name() == "isMsixPackage") {
          using GetPkgFn = LONG(WINAPI*)(UINT32*, PWSTR);
          bool is_msix = false;
          HMODULE k32 = ::GetModuleHandleW(L"kernel32.dll");
          if (k32 != nullptr) {
            auto fn = reinterpret_cast<GetPkgFn>(
                ::GetProcAddress(k32, "GetCurrentPackageFullName"));
            if (fn != nullptr) {
              UINT32 len = 0;
              LONG rc = fn(&len, nullptr);
              // ERROR_INSUFFICIENT_BUFFER (122) or ERROR_SUCCESS (0) => running as MSIX/Store app
              is_msix = (rc == ERROR_INSUFFICIENT_BUFFER || rc == ERROR_SUCCESS);
            }
          }
          result->Success(flutter::EncodableValue(is_msix));
        } else if (call.method_name() == "flashWindow") {
          if (hwnd != nullptr && ::GetForegroundWindow() != hwnd) {
            FLASHWINFO fwi{};
            fwi.cbSize = sizeof(FLASHWINFO);
            fwi.hwnd = hwnd;
            fwi.dwFlags = FLASHW_ALL | FLASHW_TIMERNOFG;
            fwi.uCount = 3;
            fwi.dwTimeout = 0;
            ::FlashWindowEx(&fwi);
          }
          result->Success(flutter::EncodableValue(true));
        } else {
          result->NotImplemented();
        }
      });
}

void FlutterWindow::OnDestroy() {
  native_channel_.reset();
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
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
