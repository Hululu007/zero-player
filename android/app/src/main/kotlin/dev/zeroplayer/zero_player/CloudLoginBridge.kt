package dev.zeroplayer.zero_player

import android.app.Activity
import android.content.Intent
import android.os.Build
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

internal class CloudLoginBridge(private val host: Activity) : MethodChannel.MethodCallHandler {
    private var pending: MethodChannel.Result? = null
    private var request = 0x4c00

    @Suppress("DEPRECATION")
    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        if (call.method == "cancel") {
            cancel()
            return result.success(null)
        }
        if (call.method != "login") return result.notImplemented()
        val site = CloudLoginSite.from(call.arguments as? String)
        if (site == null || Build.VERSION.SDK_INT < 28 || pending != null ||
            host.isFinishing || host.isDestroyed || !host.hasWindowFocus()) {
            return result.error("unavailable", null, null)
        }
        pending = result
        request = if (request == 0x4cff) 0x4c00 else request + 1
        try {
            host.startActivityForResult(
                Intent(host, CloudLoginActivity::class.java).putExtra("site", site.name),
                request
            )
        } catch (_: RuntimeException) {
            pending = null
            result.error("unavailable", null, null)
        }
    }

    fun cancel() {
        val result = pending ?: return
        pending = null
        host.finishActivity(request)
        result.success(null)
    }

    fun complete(code: Int, status: Int, data: Intent?): Boolean {
        if (code !in 0x4c00..0x4cff) return false
        if (code != request) return true
        val result = pending ?: return true
        pending = null
        when (status) {
            Activity.RESULT_OK -> result.success(data?.getStringExtra("session"))
            Activity.RESULT_CANCELED -> result.success(null)
            else -> result.error("unavailable", null, null)
        }
        return true
    }
}
