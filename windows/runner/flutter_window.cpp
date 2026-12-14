#include "flutter_window.h"

#include <optional>
#include <flutter/standard_method_codec.h>

#include "flutter/generated_plugin_registrant.h"
#include "offline_speech_inventory.h"

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {
  // Destroy while the derived class and its members are still alive. A posted
  // WM_QUIT may otherwise reach member destructors before WM_DESTROY, allowing
  // reentrant window messages to access a partially destroyed controller.
  Destroy();
}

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
  // FFmpegKit owns process-wide callback threads without a joined shutdown
  // API. Its plugin calls FreeLibrary while they can still access static
  // condition variables. Keep the already-loaded library AND dependencies
  // mapped until process exit; pinning only winpthreads leaves dangling data.
  if (::GetModuleHandleW(L"libffmpegkit.dll") != nullptr) {
    HMODULE runtime = nullptr;
    if (!::GetModuleHandleExW(GET_MODULE_HANDLE_EX_FLAG_PIN,
                              L"libffmpegkit.dll", &runtime)) {
      return false;
    }
  }
  radio_tray_ = std::make_unique<RadioTray>(GetHandle(), flutter_controller_->engine()->messenger());
  reader_fonts_ = std::make_unique<ReaderFonts>(flutter_controller_->engine()->messenger());
  speech_window_ = std::make_unique<DesktopSpeechWindow>(
      GetHandle(), flutter_controller_->engine()->messenger(),
      [this]() { speech_playback_.Stop(); });
  platform_ = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      flutter_controller_->engine()->messenger(), "zero_player/platform",
      &flutter::StandardMethodCodec::GetInstance());
  platform_->SetMethodCallHandler([this](const auto& call, auto result) {
    if (call.method_name() != "offlineSpeechInventory") {
      if (call.method_name() == "offlineSpeechSpeak" && speech_window_ &&
          speech_window_->blocked()) {
        result->Success(flutter::EncodableValue(false));
        return;
      }
      if (!speech_playback_.Handle(call, result.get())) result->NotImplemented();
      return;
    }
    if (call.arguments() && !call.arguments()->IsNull()) {
      result->Error("invalid_argument", "Voice inventory takes no arguments");
      return;
    }
    const auto installed = QueryOfflineSpeechInventory();
    using flutter::EncodableValue;
    flutter::EncodableList voices;
    for (const auto& voice : installed.voices) {
      voices.emplace_back(flutter::EncodableMap{
          {EncodableValue("id"), EncodableValue(voice.id)},
          {EncodableValue("name"), EncodableValue(voice.name)},
          {EncodableValue("language"), EncodableValue(voice.language)},
      });
    }
    result->Success(EncodableValue(flutter::EncodableMap{
        {EncodableValue("status"), EncodableValue(installed.status)},
        {EncodableValue("voices"), EncodableValue(voices)},
    }));
  });
  reader_power_ = std::make_unique<flutter::MethodChannel<flutter::EncodableValue>>(
      flutter_controller_->engine()->messenger(), "zero_player/reader_power",
      &flutter::StandardMethodCodec::GetInstance());
  reader_power_->SetMethodCallHandler([](const auto& call, auto result) {
    if (call.method_name() != "keepAwake") {
      result->NotImplemented();
      return;
    }
    const auto* active =
        call.arguments() ? std::get_if<bool>(call.arguments()) : nullptr;
    if (!active) {
      result->Error("invalid_argument", "Expected a boolean power request");
      return;
    }
    const EXECUTION_STATE flags = *active
        ? ES_CONTINUOUS | ES_DISPLAY_REQUIRED | ES_SYSTEM_REQUIRED
        : ES_CONTINUOUS;
    if (::SetThreadExecutionState(flags) == 0) {
      result->Error("power_request_failed", "Unable to update the power request");
    } else {
      result->Success();
    }
  });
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

void FlutterWindow::OnDestroy() {
  speech_window_.reset();
  speech_playback_.Stop();
  if (platform_) {
    platform_->SetMethodCallHandler(nullptr);
    platform_.reset();
  }
  if (reader_power_) {
    ::SetThreadExecutionState(ES_CONTINUOUS);
    reader_power_.reset();
  }
  reader_fonts_.reset();
  radio_tray_.reset();
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  if (speech_window_) speech_window_->OnWindowMessage(message, wparam);
  if (radio_tray_) {
    const auto result = radio_tray_->HandleMessage(message, wparam, lparam);
    if (result) return *result;
  }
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
      if (flutter_controller_) {
        flutter_controller_->engine()->ReloadSystemFonts();
      }
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
