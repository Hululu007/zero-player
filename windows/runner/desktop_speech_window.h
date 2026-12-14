#ifndef RUNNER_DESKTOP_SPEECH_WINDOW_H_
#define RUNNER_DESKTOP_SPEECH_WINDOW_H_

#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>
#include <windows.h>

#include <cstdint>
#include <functional>
#include <optional>

class DesktopSpeechWindow {
 public:
  DesktopSpeechWindow(HWND window, flutter::BinaryMessenger* messenger,
                      std::function<void()> stop_speech);
  ~DesktopSpeechWindow();

  void OnWindowMessage(UINT message, WPARAM event);
  bool blocked() const { return blocked_; }

 private:
  void Release();
  const char* Watch(int64_t id);

  HWND window_;
  flutter::MethodChannel<flutter::EncodableValue> channel_;
  std::function<void()> stop_speech_;
  std::optional<int64_t> watch_;
  bool blocked_ = false;
};

#endif  // RUNNER_DESKTOP_SPEECH_WINDOW_H_
