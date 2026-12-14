package dev.zeroplayer.zero_player

import android.content.Context
import android.os.Handler
import android.os.Looper
import android.speech.tts.TextToSpeech
import android.speech.tts.UtteranceProgressListener
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/** Single-session speech playback restricted to an engine's installed local voices. */
internal class OfflineSpeechPlayback(
    private val context: Context,
    private val canSpeak: (String?, String) -> Boolean,
    private val onFocusLost: (String) -> Unit
) {
    private data class Input(
        val id: String, val voice: String, val text: String, val background: String?,
        val result: MethodChannel.Result
    )

    private val main = Handler(Looper.getMainLooper())
    private val focus = ReaderSpeechAudioFocus(context, main) { reason ->
        end(reason)
        onFocusLost(reason)
    }
    private var engine: TextToSpeech? = null
    private var initialized = false
    private var generation = 0
    private var initializingTimeout: Runnable? = null
    private var pending: Input? = null
    private var utterance: String? = null
    private var state = "interrupted"
    private var ending: Pair<String, String>? = null

    fun handle(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "offlineSpeechSpeak" -> {
                val args = call.arguments as? Map<*, *>
                val id = args?.get("id") as? String
                val voice = args?.get("voice") as? String
                val text = args?.get("text") as? String
                val background = args?.get("background") as? String
                if (id.isNullOrEmpty() || id.length > 64 || voice.isNullOrEmpty() ||
                    voice.length > 256 || text.isNullOrBlank() || text.length > 900 || '\u0000' in text ||
                    !canSpeak(background, id)) {
                    result.success(false)
                    return
                }
                speak(Input(id, voice, text, background, result))
            }
            "offlineSpeechStatus" -> {
                val id = call.arguments as? String
                val ended = ending
                result.success(when {
                    id != null && id == utterance -> state
                    id != null && ended?.first == id -> ended.second
                    else -> "interrupted"
                })
            }
            "offlineSpeechStop" -> {
                val id = call.arguments as? String
                if (id != null && (pending?.id == id || utterance == id)) close()
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    private fun speak(input: Input) {
        ending = null
        pending?.result?.success(false)
        pending = input
        if (initialized) {
            dispatch()
            return
        }
        if (engine != null) return
        val revision = ++generation
        val timeout = Runnable { if (generation == revision) close() }
        initializingTimeout = timeout
        main.postDelayed(timeout, 4_000L)
        try {
            engine = TextToSpeech(context) { status ->
                main.post {
                    if (generation == revision) {
                        main.removeCallbacks(timeout)
                        initializingTimeout = null
                        if (status != TextToSpeech.SUCCESS || !prepareEngine()) close()
                        else {
                            initialized = true
                            dispatch()
                        }
                    }
                }
            }
        } catch (_: Exception) {
            close()
        }
    }

    private fun prepareEngine(): Boolean = runCatching {
        val speech = engine ?: return@runCatching false
        if (speech.setAudioAttributes(focus.attributes) != TextToSpeech.SUCCESS) return@runCatching false
        speech.setOnUtteranceProgressListener(object : UtteranceProgressListener() {
            override fun onStart(utteranceId: String?) = publish(utteranceId, "speaking")
            override fun onDone(utteranceId: String?) = publish(utteranceId, "complete")
            @Deprecated("Android also supplies an error-code overload")
            override fun onError(utteranceId: String?) = publish(utteranceId, "interrupted")
            override fun onStop(utteranceId: String?, interrupted: Boolean) = publish(utteranceId, "interrupted")
        }) == TextToSpeech.SUCCESS
    }.getOrDefault(false)

    private fun dispatch() {
        val request = pending ?: return
        pending = null
        val started = runCatching {
            if (!canSpeak(request.background, request.id)) return@runCatching false
            val speech = engine ?: return@runCatching false
            val voice = speech.voices?.firstOrNull {
                it.name == request.voice && !it.isNetworkConnectionRequired &&
                    it.features?.contains(TextToSpeech.Engine.KEY_FEATURE_NOT_INSTALLED) == false
            } ?: return@runCatching false
            if (!focus.claim() || speech.setVoice(voice) != TextToSpeech.SUCCESS) return@runCatching false
            utterance = request.id
            state = "preparing"
            speech.speak(request.text, TextToSpeech.QUEUE_FLUSH, null, request.id) == TextToSpeech.SUCCESS
        }.getOrDefault(false)
        if (!started) close()
        request.result.success(started)
    }

    private fun publish(id: String?, status: String) {
        main.post {
            if (id != null && utterance == id && (state == "preparing" || state == "speaking")) {
                state = status
            }
        }
    }

    fun end(reason: String) {
        val id = utterance ?: pending?.id
        if (id != null) ending = id to reason
        close()
    }

    fun close() {
        generation++
        initializingTimeout?.let(main::removeCallbacks)
        initializingTimeout = null
        val rejected = pending
        pending = null
        utterance = null
        state = "interrupted"
        val current = engine
        engine = null
        initialized = false
        runCatching { current?.stop() }
        runCatching { current?.shutdown() }
        focus.release()
        rejected?.result?.success(false)
    }
}
