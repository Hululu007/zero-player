package dev.zeroplayer.zero_player

import android.app.Activity
import android.content.Intent
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.ResultReceiver
import androidx.core.content.ContextCompat
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/** Owns the single link between the Activity's speech queue and its service. */
internal class AndroidSpeechBackgroundBridge(
    private val activity: Activity,
    private val channel: MethodChannel,
    private val resumed: () -> Boolean,
    private val stopSpeech: (String?) -> Unit
) : AutoCloseable {
    private class Lease(
        val id: String,
        val initialUtterance: String?,
        val cachedAudio: Boolean,
        var reply: MethodChannel.Result?
    ) {
        var running = false
        var timeout: Runnable? = null
    }

    private val main = Handler(Looper.getMainLooper())
    private val cachedFocus: ReaderSpeechAudioFocus = ReaderSpeechAudioFocus(activity, main) { reason ->
        stopClip()
        finish(reason, stopOutput = false)
    }
    private val clip = ReaderSpeechClip(cachedFocus.attributes)
    private var current: Lease? = null

    init {
        channel.setMethodCallHandler(::handle)
    }

    private fun handle(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "startClip" -> {
                val args = call.arguments as? Map<*, *>
                val started = args != null && clipAllowed() && cachedFocus.claim() && clip.start(args)
                if (!started) releaseUnusedFocus()
                result.success(started)
            }
            "clipPosition" -> {
                if (!clipAllowed()) stopClip()
                result.success(clip.position(call.arguments as? String))
            }
            "stopClip" -> {
                (call.arguments as? String)?.let { clip.stop(it) }
                releaseUnusedFocus()
                result.success(null)
            }
            "start" -> start(call, result)
            "release" -> {
                if (current?.id == call.arguments) finish(null, stopOutput = false)
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    private fun clipAllowed(): Boolean {
        val lease = current
        return readerSpeechDeviceAvailable(activity) &&
            (resumed() || (lease != null && lease.cachedAudio && lease.running))
    }

    private fun releaseUnusedFocus() {
        if (!clip.active && current?.let { it.running && it.cachedAudio } != true) cachedFocus.release()
    }

    private fun stopClip() {
        clip.stop()
        releaseUnusedFocus()
    }

    private fun start(call: MethodCall, result: MethodChannel.Result) {
        val args = call.arguments as? Map<*, *>
        val id = args?.get("id") as? String
        val utterance = args?.get("utterance") as? String
        val cachedAudio = args?.get("cachedAudio") == true
        if (id.isNullOrEmpty() || id.length > 64 || (utterance?.length ?: 0) > 64 ||
            current != null || !resumed() || !readerSpeechDeviceAvailable(activity)) {
            result.success(false)
            return
        }

        val lease = Lease(id, utterance, cachedAudio, result)
        current = lease
        val timeout = Runnable { if (current === lease) finish(null, stopOutput = false) }
        lease.timeout = timeout
        main.postDelayed(timeout, 3500)
        val receiver = object : ResultReceiver(main) {
            override fun onReceiveResult(code: Int, data: Bundle?) {
                if (current !== lease) return
                if (code == ReaderSpeechForegroundService.READY && resumed() &&
                    readerSpeechDeviceAvailable(activity) && (!lease.cachedAudio || cachedFocus.claim())) {
                    main.removeCallbacks(timeout)
                    lease.timeout = null
                    lease.running = true
                    lease.reply?.success(true)
                    lease.reply = null
                } else {
                    val reason = data?.getString(ReaderSpeechForegroundService.REASON) ?: "service"
                    finish(reason, stopOutput = lease.running || reason == "deviceLock")
                }
            }
        }
        try {
            ContextCompat.startForegroundService(activity, serviceIntent()
                .setAction(ReaderSpeechForegroundService.START)
                .putExtra(ReaderSpeechForegroundService.LEASE, id)
                .putExtra(ReaderSpeechForegroundService.CACHED_AUDIO, cachedAudio)
                .putExtra(ReaderSpeechForegroundService.REPLY, receiver))
        } catch (_: Exception) {
            finish(null, stopOutput = false)
        }
    }

    fun canSpeak(visible: Boolean, id: String?, utterance: String): Boolean {
        if (!readerSpeechDeviceAvailable(activity)) return false
        val lease = current?.takeIf { it.running && !it.cachedAudio }
        return if (id != null) lease?.id == id
        else visible || lease?.initialUtterance == utterance
    }

    fun holdWhenActivityStops(): Boolean {
        if (!clipAllowed()) stopClip()
        if (!readerSpeechDeviceAvailable(activity)) {
            finish("deviceLock", stopOutput = true)
            return false
        }
        return current?.running == true
    }

    fun audioFocusLost(reason: String) = finish(reason, stopOutput = false)

    private fun finish(reason: String?, stopOutput: Boolean) {
        val lease = current ?: return
        current = null
        lease.timeout?.let(main::removeCallbacks)
        if (lease.cachedAudio) {
            if (lease.running && (stopOutput || reason != null || !resumed())) stopClip()
            releaseUnusedFocus()
        }
        else if (stopOutput) stopSpeech(reason)
        runCatching { activity.stopService(serviceIntent()) }
        lease.reply?.success(false)
        lease.reply = null
        if (lease.running && reason != null) {
            channel.invokeMethod("ended", mapOf("id" to lease.id, "reason" to reason))
        }
    }

    private fun serviceIntent() = Intent(activity, ReaderSpeechForegroundService::class.java)

    override fun close() {
        channel.setMethodCallHandler(null)
        stopClip()
        finish("service", stopOutput = true)
    }
}
