#include "offline_speech_playback.h"

#include <algorithm>

#include "offline_speech_inventory.h"

namespace {
using flutter::EncodableMap;
using flutter::EncodableValue;

const std::string* Field(const EncodableMap& map, const char* key) {
  const auto found = map.find(EncodableValue(key));
  return found == map.end() ? nullptr : std::get_if<std::string>(&found->second);
}

std::wstring Wide(const std::string& text) {
  if (text.empty() || text.size() > 4096 || text.find('\0') != std::string::npos) {
    return {};
  }
  const auto length = static_cast<int>(text.size());
  const auto units = ::MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS,
                                          text.data(), length, nullptr, 0);
  if (units <= 0) return {};
  std::wstring value(static_cast<size_t>(units), L'\0');
  if (::MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, text.data(), length,
                            value.data(), units) != units) {
    return {};
  }
  return value;
}
}  // namespace

bool OfflineSpeechPlayback::Handle(
    const flutter::MethodCall<flutter::EncodableValue>& call,
    flutter::MethodResult<flutter::EncodableValue>* result) {
  const auto& method = call.method_name();
  if (method == "offlineSpeechSpeak") {
    result->Success(EncodableValue(Speak(call.arguments())));
    return true;
  }
  if (method != "offlineSpeechStatus" && method != "offlineSpeechStop") {
    return false;
  }
  const auto* id = call.arguments() ? std::get_if<std::string>(call.arguments()) : nullptr;
  const bool matching = id && !utterance_.empty() && utterance_ == *id;
  if (method == "offlineSpeechStop") {
    if (matching) Stop();
    result->Success();
  } else {
    SPVOICESTATUS state{};
    const char* value = "interrupted";
    if (matching && voice_ && SUCCEEDED(voice_->GetStatus(&state, nullptr))) {
      value = state.dwRunningState == SPRS_DONE ? "complete" : "speaking";
    }
    result->Success(EncodableValue(value));
  }
  return true;
}

bool OfflineSpeechPlayback::Speak(const flutter::EncodableValue* args) {
  const auto* map = args ? std::get_if<EncodableMap>(args) : nullptr;
  if (!map) return false;
  const auto* id = Field(*map, "id");
  const auto* voice = Field(*map, "voice");
  const auto* text = Field(*map, "text");
  if (!id || id->empty() || id->size() > 64 || !voice || !text) return false;
  const auto sentence = Wide(*text);
  if (sentence.empty() || sentence.size() > 900 || !SelectVoice(*voice)) {
    return false;
  }
  if (FAILED(voice_->Speak(sentence.c_str(),
                          SPF_ASYNC | SPF_IS_NOT_XML | SPF_PURGEBEFORESPEAK,
                          nullptr))) {
    Stop();
    return false;
  }
  utterance_ = *id;
  return true;
}

bool OfflineSpeechPlayback::SelectVoice(const std::string& id) {
  if (voice_ && voice_id_ == id) return true;
  Stop();
  const auto inventory = QueryOfflineSpeechInventory();
  if (std::none_of(inventory.voices.begin(), inventory.voices.end(),
                   [&id](const auto& voice) { return voice.id == id; })) {
    return false;
  }
  const auto name = Wide(id);
  Microsoft::WRL::ComPtr<ISpObjectToken> token;
  if (name.empty() ||
      FAILED(::CoCreateInstance(CLSID_SpObjectToken, nullptr,
                                CLSCTX_INPROC_SERVER,
                                IID_PPV_ARGS(token.GetAddressOf()))) ||
      FAILED(token->SetId(nullptr, name.c_str(), FALSE)) ||
      FAILED(::CoCreateInstance(CLSID_SpVoice, nullptr, CLSCTX_INPROC_SERVER,
                                IID_PPV_ARGS(voice_.GetAddressOf()))) ||
      FAILED(voice_->SetVoice(token.Get()))) {
    Stop();
    return false;
  }
  voice_id_ = id;
  return true;
}

void OfflineSpeechPlayback::Stop() {
  utterance_.clear();
  voice_id_.clear();
  if (voice_) voice_->Speak(L"", SPF_ASYNC | SPF_PURGEBEFORESPEAK, nullptr);
  voice_.Reset();
}
