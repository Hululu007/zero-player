#include "desktop_speech_window.h"

#include <flutter/standard_method_codec.h>
#include <wtsapi32.h>

#include <utility>

namespace {
// Check the current session only. The system's user and domain fields remain
// in the native buffer and are never forwarded over the method channel.
std::optional<bool> SessionUnlocked() {
  LPWSTR data = nullptr;
  DWORD bytes = 0;
  if (!::WTSQuerySessionInformationW(WTS_CURRENT_SERVER_HANDLE,
                                     WTS_CURRENT_SESSION, WTSSessionInfoEx,
                                     &data, &bytes)) {
    return std::nullopt;
  }
  std::optional<bool> unlocked;
  if (data != nullptr && bytes >= sizeof(WTSINFOEXW)) {
    const auto* info = reinterpret_cast<const WTSINFOEXW*>(data);
    if (info->Level == 1) {
      const auto& session = info->Data.WTSInfoExLevel1;
      if (session.SessionState != WTSActive ||
          session.SessionFlags == WTS_SESSIONSTATE_LOCK) {
        unlocked = false;
      } else if (session.SessionFlags == WTS_SESSIONSTATE_UNLOCK) {
        unlocked = true;
      }
    }
  }
  ::WTSFreeMemory(data);
  return unlocked;
}
}  // namespace

DesktopSpeechWindow::DesktopSpeechWindow(
    HWND window, flutter::BinaryMessenger* messenger,
    std::function<void()> stop_speech)
    : window_(window),
      channel_(messenger, "zero_player/desktop_speech_window",
               &flutter::StandardMethodCodec::GetInstance()),
      stop_speech_(std::move(stop_speech)) {
  channel_.SetMethodCallHandler([this](const auto& call, auto result) {
    if (call.method_name() != "watch" && call.method_name() != "release") {
      result->NotImplemented();
      return;
    }
    const auto id =
        call.arguments() ? call.arguments()->TryGetLongValue() : std::nullopt;
    if (!id || *id < 1) {
      result->Error("invalid_argument", "A speech session identifier is required");
      return;
    }
    if (call.method_name() == "watch") {
      result->Success(flutter::EncodableValue(Watch(*id)));
    } else {
      if (watch_ == id) Release();
      result->Success();
    }
  });
}

DesktopSpeechWindow::~DesktopSpeechWindow() {
  channel_.SetMethodCallHandler(nullptr);
  Release();
}

const char* DesktopSpeechWindow::Watch(int64_t id) {
  Release();
  if (!::WTSRegisterSessionNotification(window_, NOTIFY_FOR_THIS_SESSION)) {
    return "unavailable";
  }
  watch_ = id;
  const auto unlocked = SessionUnlocked();
  if (unlocked == true) return "ready";
  Release();
  return unlocked == false ? "blocked" : "unavailable";
}

void DesktopSpeechWindow::Release() {
  if (watch_) ::WTSUnRegisterSessionNotification(window_);
  watch_.reset();
  blocked_ = false;
}

void DesktopSpeechWindow::OnWindowMessage(UINT message, WPARAM event) {
  if (!watch_ || blocked_) return;
  const bool lock_or_disconnect =
      message == WM_WTSSESSION_CHANGE &&
      (event == WTS_SESSION_LOCK || event == WTS_SESSION_LOGOFF ||
       event == WTS_CONSOLE_DISCONNECT || event == WTS_REMOTE_DISCONNECT);
  if (!lock_or_disconnect &&
      !(message == WM_POWERBROADCAST && event == PBT_APMSUSPEND)) {
    return;
  }
  blocked_ = true;
  stop_speech_();
  channel_.InvokeMethod(
      "blocked", std::make_unique<flutter::EncodableValue>(*watch_));
}
