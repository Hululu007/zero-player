package dev.zeroplayer.zero_player

import android.app.KeyguardManager
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.ServiceInfo
import android.media.AudioManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.IBinder
import android.os.PowerManager
import android.os.ResultReceiver
import androidx.core.content.ContextCompat
import androidx.core.content.IntentCompat

internal fun readerSpeechDeviceAvailable(context: Context): Boolean {
    val power = context.getSystemService(PowerManager::class.java)
    val keyguard = context.getSystemService(KeyguardManager::class.java)
    return power?.isInteractive == true && keyguard?.isKeyguardLocked == false
}

/** Keeps explicitly detached reader speech eligible for background audio. */
class ReaderSpeechForegroundService : Service() {
    private var leaseId: String? = null
    private var client: ResultReceiver? = null
    private var watching = false
    private val deviceEvents = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            when (intent.action) {
                Intent.ACTION_SCREEN_OFF -> finish("deviceLock")
                AudioManager.ACTION_AUDIO_BECOMING_NOISY -> finish("output")
            }
        }
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val id = intent?.getStringExtra(LEASE)
        val action = intent?.action
        when {
            intent != null && id != null && action == START -> startLease(intent, id, startId)
            id != null && id == leaseId && action == STOP -> finish("user")
            leaseId == null -> stopSelf(startId)
        }
        return START_NOT_STICKY
    }

    private fun startLease(intent: Intent, id: String, startId: Int) {
        val reply = IntentCompat.getParcelableExtra(intent, REPLY, ResultReceiver::class.java)
        val available = readerSpeechDeviceAvailable(this)
        if (reply == null || leaseId != null || !available) {
            reply?.send(ENDED, Bundle().apply { putString(REASON, if (available) "service" else "deviceLock") })
            if (leaseId == null) stopSelf(startId)
            return
        }
        leaseId = id
        client = reply
        try {
            val launch = PendingIntent.getActivity(
                this, 0, Intent(this, MainActivity::class.java)
                    .addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP),
                PendingIntent.FLAG_IMMUTABLE
            )
            val title = if (intent.getBooleanExtra(CACHED_AUDIO, false)) "离线缓存朗读" else "系统离线朗读"
            val notice = notification(launch, id, title)
            if (Build.VERSION.SDK_INT >= 29) {
                startForeground(NOTIFICATION, notice, ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK)
            } else {
                startForeground(NOTIFICATION, notice)
            }
            ContextCompat.registerReceiver(this, deviceEvents, IntentFilter().apply {
                addAction(Intent.ACTION_SCREEN_OFF)
                addAction(AudioManager.ACTION_AUDIO_BECOMING_NOISY)
            }, ContextCompat.RECEIVER_NOT_EXPORTED)
            watching = true
            if (readerSpeechDeviceAvailable(this)) reply.send(READY, null)
            else finish("deviceLock")
        } catch (_: Exception) {
            finish("service")
        }
    }

    private fun notification(launch: PendingIntent, id: String, title: String): Notification {
        getSystemService(NotificationManager::class.java).createNotificationChannel(
            NotificationChannel(CHANNEL, "阅读朗读", NotificationManager.IMPORTANCE_LOW)
        )
        val stop = PendingIntent.getService(
            this, 0, Intent(this, ReaderSpeechForegroundService::class.java)
                .setAction(STOP)
                .setData(Uri.fromParts("zero-player-speech", id, null))
                .putExtra(LEASE, id),
            PendingIntent.FLAG_IMMUTABLE
        )
        val builder = Notification.Builder(this, CHANNEL)
            .setSmallIcon(android.R.drawable.ic_media_play)
            .setContentTitle(title)
            .setContentIntent(launch)
            .setCategory(Notification.CATEGORY_SERVICE)
            .setVisibility(Notification.VISIBILITY_SECRET)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .addAction(Notification.Action.Builder(android.R.drawable.ic_menu_close_clear_cancel, "停止朗读", stop).build())
        if (Build.VERSION.SDK_INT >= 31) {
            builder.setForegroundServiceBehavior(Notification.FOREGROUND_SERVICE_IMMEDIATE)
        }
        return builder.build()
    }

    private fun finish(reason: String) {
        reportEnd(reason)
        stopSelf()
    }

    private fun reportEnd(reason: String) {
        val reply = client
        client = null
        reply?.send(ENDED, Bundle().apply { putString(REASON, reason) })
    }

    override fun onTaskRemoved(rootIntent: Intent?) {
        finish("service")
        super.onTaskRemoved(rootIntent)
    }

    override fun onDestroy() {
        if (watching) unregisterReceiver(deviceEvents)
        watching = false
        stopForeground(STOP_FOREGROUND_REMOVE)
        reportEnd("service")
        super.onDestroy()
    }

    companion object {
        internal const val START = "dev.zeroplayer.zero_player.readerSpeech.START"
        private const val STOP = "dev.zeroplayer.zero_player.readerSpeech.STOP"
        internal const val LEASE = "lease"
        internal const val CACHED_AUDIO = "cachedAudio"
        internal const val REPLY = "reply"
        internal const val REASON = "reason"
        internal const val READY = 1
        internal const val ENDED = 2
        private const val CHANNEL = "reader_speech"
        private const val NOTIFICATION = 403
    }
}
