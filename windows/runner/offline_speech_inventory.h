#ifndef RUNNER_OFFLINE_SPEECH_INVENTORY_H_
#define RUNNER_OFFLINE_SPEECH_INVENTORY_H_

#include <string>
#include <vector>

struct OfflineSpeechVoice {
  std::string id;
  std::string name;
  std::string language;
};

struct OfflineSpeechInventory {
  const char* status;
  std::vector<OfflineSpeechVoice> voices;
};

// This queries installed SAPI token metadata on the already-initialized COM
// thread. It never creates a synthesizer or opens a voice.
OfflineSpeechInventory QueryOfflineSpeechInventory();

#endif  // RUNNER_OFFLINE_SPEECH_INVENTORY_H_
