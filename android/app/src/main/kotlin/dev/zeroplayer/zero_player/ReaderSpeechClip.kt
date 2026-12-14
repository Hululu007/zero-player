package dev.zeroplayer.zero_player

import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioTrack

/** A single bounded, in-memory PCM sentence. Its playback head counts frames, not bytes. */
internal class ReaderSpeechClip(private val attributes: AudioAttributes) {
    private var track: AudioTrack? = null
    private var id: String? = null
    val active get() = track != null

    fun start(args: Map<*, *>): Boolean {
        val key = args["id"] as? String ?: return false
        val samples = args["samples"] as? ByteArray ?: return false
        val rate = args["rate"] as? Int ?: return false
        val channels = args["channels"] as? Int ?: return false
        if (active || key.length !in 1..64 || rate !in 8000..48000 || channels !in 1..2 ||
            samples.isEmpty() || samples.size > 512 * 1024 - 44 || samples.size % (2 * channels) != 0
        ) return false
        return try {
            val format = AudioFormat.Builder()
                .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                .setChannelMask(if (channels == 1) AudioFormat.CHANNEL_OUT_MONO else AudioFormat.CHANNEL_OUT_STEREO)
                .setSampleRate(rate)
                .build()
            val output = AudioTrack.Builder()
                .setAudioAttributes(attributes)
                .setAudioFormat(format)
                .setTransferMode(AudioTrack.MODE_STATIC)
                .setBufferSizeInBytes(samples.size)
                .build()
            track = output
            id = key
            check(output.write(samples, 0, samples.size) == samples.size)
            output.play()
            true
        } catch (_: Exception) {
            stop()
            false
        }
    }

    fun position(key: String?): Int? {
        if (key == null || id != key) return null
        return runCatching { track?.playbackHeadPosition }.getOrNull()
    }

    fun stop(key: String? = id) {
        if (key != id) return
        val output = track ?: return
        track = null
        id = null
        runCatching { output.pause() }
        runCatching { output.release() }
    }
}
