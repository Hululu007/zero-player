package dev.zeroplayer.zero_player

import android.content.Context
import android.content.Intent
import android.os.Handler
import android.os.Looper
import android.speech.tts.TextToSpeech
import io.flutter.plugin.common.MethodChannel

/** Queries the OS engine's declared local voices without requesting audio or voice data. */
internal class OfflineSpeechInventory(private val context: Context) {
    private val main = Handler(Looper.getMainLooper())
    private var active: Probe? = null

    private class Probe(val result: MethodChannel.Result) {
        var engine: TextToSpeech? = null
        lateinit var timeout: Runnable
    }

    fun query(result: MethodChannel.Result) {
        if (active != null) {
            result.success(inventory("unavailable"))
            return
        }
        val hasEngine = runCatching { hasSpeechService() }.getOrNull()
        if (hasEngine != true) {
            result.success(inventory(if (hasEngine == false) "noEngine" else "unavailable"))
            return
        }

        val probe = Probe(result)
        active = probe
        probe.timeout = Runnable { finish(probe, inventory("unavailable")) }
        main.postDelayed(probe.timeout, 4_000L)
        try {
            probe.engine = TextToSpeech(context) { status ->
                // Initialization failure can be delivered before the constructor returns.
                main.post {
                    if (active === probe) {
                        val voices = if (status == TextToSpeech.SUCCESS) installedVoices(probe) else null
                        val response = when {
                            voices == null -> inventory("unavailable")
                            voices.isEmpty() -> inventory("noOfflineVoices")
                            else -> inventory("available", voices)
                        }
                        finish(probe, response)
                    }
                }
            }
        } catch (_: Exception) {
            finish(probe, inventory("unavailable"))
        }
    }

    @Suppress("DEPRECATION")
    private fun hasSpeechService(): Boolean = context.packageManager.queryIntentServices(
        Intent(TextToSpeech.Engine.INTENT_ACTION_TTS_SERVICE), 0
    ).isNotEmpty()

    private fun installedVoices(probe: Probe): List<Map<String, String>>? = runCatching {
        probe.engine?.voices?.asSequence()
            ?.filter { voice ->
                !voice.isNetworkConnectionRequired && voice.features?.contains(
                    TextToSpeech.Engine.KEY_FEATURE_NOT_INSTALLED
                ) == false
            }
            ?.map { voice -> voice.name to voice.locale.toLanguageTag() }
            ?.filter { (name, language) -> name.isNotBlank() && name.length <= 256 && language != "und" }
            ?.distinct()
            ?.sortedWith(compareBy({ it.second }, { it.first }))
            ?.take(256)
            ?.map { (name, language) -> mapOf("id" to name, "language" to language) }
            ?.toList()
    }.getOrNull()

    private fun finish(probe: Probe, response: Map<String, Any>) {
        if (active !== probe) return
        active = null
        main.removeCallbacks(probe.timeout)
        runCatching { probe.engine?.shutdown() }
        probe.result.success(response)
    }

    fun close() {
        active?.let { finish(it, inventory("unavailable")) }
    }

    private fun inventory(
        status: String, voices: List<Map<String, String>> = emptyList()
    ): Map<String, Any> = mapOf("status" to status, "voices" to voices)
}
