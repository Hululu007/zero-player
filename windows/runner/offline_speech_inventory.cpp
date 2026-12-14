#include "offline_speech_inventory.h"

#include <windows.h>
#include <sapi.h>
#include <sperror.h>
#include <wrl/client.h>

#include <algorithm>
#include <cwchar>
#include <memory>
#include <string_view>
#include <tuple>
#include <utility>

#include "utils.h"

namespace {
using Microsoft::WRL::ComPtr;
using TaskString = std::unique_ptr<wchar_t, decltype(&::CoTaskMemFree)>;
constexpr size_t kMaxVoices = 256;
constexpr size_t kMaxValueLength = 256;

std::wstring ReadString(ISpDataKey* key, const wchar_t* name) {
  wchar_t* raw = nullptr;
  const HRESULT result = key->GetStringValue(name, &raw);
  const TaskString value(raw, ::CoTaskMemFree);
  if (FAILED(result) || !value) return {};
  const size_t length = wcsnlen(value.get(), kMaxValueLength + 1);
  if (length > kMaxValueLength) return {};
  return std::wstring(value.get(), length);
}

std::string LanguageTag(const std::wstring& value) {
  wchar_t* end = nullptr;
  const unsigned long language = std::wcstoul(value.c_str(), &end, 16);
  if (language == 0 || language > 0xFFFF ||
      end != value.c_str() + value.size()) {
    return {};
  }
  wchar_t name[LOCALE_NAME_MAX_LENGTH];
  const LCID locale = MAKELCID(static_cast<LANGID>(language), SORT_DEFAULT);
  if (::LCIDToLocaleName(locale, name, LOCALE_NAME_MAX_LENGTH,
                       LOCALE_ALLOW_NEUTRAL_NAMES) <= 0) {
    return {};
  }
  return Utf8FromUtf16(name);
}

void AppendVoice(ISpDataKey* tokens, const wchar_t* key,
                 std::vector<OfflineSpeechVoice>& voices) {
  const std::wstring id_path = std::wstring(SPCAT_VOICES L"\\Tokens\\") + key;
  if (id_path.size() > kMaxValueLength) return;
  const auto id = Utf8FromUtf16(id_path.c_str());
  ComPtr<ISpDataKey> token;
  if (id.empty() || FAILED(tokens->OpenKey(key, &token))) return;
  ComPtr<ISpDataKey> attributes;
  if (FAILED(token->OpenKey(L"Attributes", &attributes))) return;
  const auto name = Utf8FromUtf16(ReadString(token.Get(), nullptr).c_str());
  const auto languages = ReadString(attributes.Get(), L"Language");
  std::wstring_view remaining(languages);
  while (!remaining.empty() && voices.size() < kMaxVoices) {
    const auto separator = remaining.find(L';');
    auto tag = LanguageTag(std::wstring(remaining.substr(0, separator)));
    if (!tag.empty()) voices.push_back({id, name, std::move(tag)});
    if (separator == std::wstring_view::npos) break;
    remaining.remove_prefix(separator + 1);
  }
}
}  // namespace

OfflineSpeechInventory QueryOfflineSpeechInventory() {
  ComPtr<ISpObjectTokenCategory> category;
  HRESULT result = ::CoCreateInstance(CLSID_SpObjectTokenCategory, nullptr,
                                      CLSCTX_INPROC_SERVER,
                                      IID_PPV_ARGS(category.GetAddressOf()));
  if (result == REGDB_E_CLASSNOTREG) return {"noEngine", {}};
  if (FAILED(result)) return {"unavailable", {}};
  result = category->SetId(SPCAT_VOICES, FALSE);
  if (result == SPERR_NOT_FOUND) return {"noOfflineVoices", {}};
  if (FAILED(result)) return {"unavailable", {}};

  // Read static registered tokens directly. Category enumeration can load
  // provider-specific enumerator components even without speaking a sentence.
  ComPtr<ISpDataKey> tokens;
  result = category->OpenKey(L"Tokens", &tokens);
  if (result == SPERR_NOT_FOUND) return {"noOfflineVoices", {}};
  if (FAILED(result)) return {"unavailable", {}};
  std::vector<OfflineSpeechVoice> voices;
  for (ULONG index = 0; index < kMaxVoices && voices.size() < kMaxVoices;
       ++index) {
    wchar_t* raw = nullptr;
    result = tokens->EnumKeys(index, &raw);
    const TaskString key(raw, ::CoTaskMemFree);
    if (result == SPERR_NO_MORE_ITEMS) break;
    if (FAILED(result) || !key) return {"unavailable", {}};
    if (wcsnlen(key.get(), kMaxValueLength + 1) <= kMaxValueLength) {
      AppendVoice(tokens.Get(), key.get(), voices);
    }
  }
  if (voices.empty()) return {"noOfflineVoices", {}};
  std::sort(voices.begin(), voices.end(),
            [](const auto& first, const auto& second) {
              return std::tie(first.language, first.name, first.id) <
                     std::tie(second.language, second.name, second.id);
            });
  return {"available", std::move(voices)};
}
