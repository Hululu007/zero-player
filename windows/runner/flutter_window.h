#ifndef RUNNER_FLUTTER_WINDOW_H_
#define RUNNER_FLUTTER_WINDOW_H_

#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>

#include <memory>

#include "desktop_speech_window.h"
#include "win32_window.h"
#include "radio_tray.h"
#include "reader_fonts.h"
#include "offline_speech_playback.h"

// A window that does nothing but host a Flutter view.
class FlutterWindow : public Win32Window {
 public:
  // Creates a new FlutterWindow hosting a Flutter view running |project|.
  explicit FlutterWindow(const flutter::DartProject& project);
  virtual ~FlutterWindow();

 protected:
  // Win32Window:
  bool OnCreate() override;
  void OnDestroy() override;
  LRESULT MessageHandler(HWND window, UINT const message, WPARAM const wparam,
                         LPARAM const lparam) noexcept override;

 private:
  // The project to run.
  flutter::DartProject project_;

  // The Flutter instance hosted by this window.
  std::unique_ptr<flutter::FlutterViewController> flutter_controller_;
  std::unique_ptr<RadioTray> radio_tray_;
  std::unique_ptr<ReaderFonts> reader_fonts_;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> reader_power_;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> platform_;
  OfflineSpeechPlayback speech_playback_;
  std::unique_ptr<DesktopSpeechWindow> speech_window_;
};

#endif  // RUNNER_FLUTTER_WINDOW_H_
