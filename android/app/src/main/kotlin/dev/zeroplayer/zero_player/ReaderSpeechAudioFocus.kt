package dev.zeroplayer.zero_player

import android.content.Context
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.os.Handler

internal class ReaderSpeechAudioFocus(
    private val context: Context,
    private val main: Handler,
    private val onLost: (String) -> Unit
) {
    private val audio = context.getSystemService(AudioManager::class.java)
    val attributes: AudioAttributes = AudioAttributes.Builder()
        .setUsage(AudioAttributes.USAGE_MEDIA)
        .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
        .build()
    private var held: AudioFocusRequest? = null

    fun claim(): Boolean {
        if (held != null) return true
        lateinit var request: AudioFocusRequest
        request = AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN_TRANSIENT)
            .setAudioAttributes(attributes)
            .setWillPauseWhenDucked(true)
            .setOnAudioFocusChangeListener({ change ->
                if (held === request && change < AudioManager.AUDIOFOCUS_GAIN) {
                    val reason = if (readerSpeechDeviceAvailable(context)) "audioFocus" else "deviceLock"
                    release()
                    onLost(reason)
                }
            }, main)
            .build()
        val granted = runCatching { audio?.requestAudioFocus(request) }.getOrNull()
        if (granted != AudioManager.AUDIOFOCUS_REQUEST_GRANTED) return false
        held = request
        return true
    }

    fun release() {
        val request = held ?: return
        held = null
        runCatching { audio?.abandonAudioFocusRequest(request) }
    }
}
