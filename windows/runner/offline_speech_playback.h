#ifndef RUNNER_OFFLINE_SPEECH_PLAYBACK_H_
#define RUNNER_OFFLINE_SPEECH_PLAYBACK_H_

#include <flutter/method_call.h>
#include <flutter/method_result.h>
#include <flutter/encodable_value.h>
#include <windows.h>
#include <sapi.h>
#include <wrl/client.h>

#include <string>

class OfflineSpeechPlayback {
 public:
  bool Handle(const flutter::MethodCall<flutter::EncodableValue>& call,
              flutter::MethodResult<flutter::EncodableValue>* result);
  void Stop();

 private:
  bool Speak(const flutter::EncodableValue* args);
  bool SelectVoice(const std::string& id);

  Microsoft::WRL::ComPtr<ISpVoice> voice_;
  std::string voice_id_;
  std::string utterance_;
};

#endif  // RUNNER_OFFLINE_SPEECH_PLAYBACK_H_
