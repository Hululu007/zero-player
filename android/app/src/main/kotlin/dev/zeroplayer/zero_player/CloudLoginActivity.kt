package dev.zeroplayer.zero_player

import android.annotation.SuppressLint
import android.app.Activity
import android.app.AlertDialog
import android.app.Application
import android.content.Intent
import android.graphics.Bitmap
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.view.View
import android.view.WindowManager
import android.webkit.*
import android.widget.*
import java.io.ByteArrayInputStream

// This process owns a dedicated WebView data directory. Never use the app's default profile.
class CloudLoginActivity : Activity() {
    private val timer = Handler(Looper.getMainLooper())
    private lateinit var site: CloudLoginSite
    private var page: WebView? = null
    private var cookies: CookieManager? = null
    @Volatile private var closing = false
    private var prompt: AlertDialog? = null
    private lateinit var status: TextView
    private lateinit var retry: Button
    private lateinit var confirmButton: Button
    private var loadId = 0
    private var loading = false
    private val expiresAt = SystemClock.elapsedRealtime() + 300_000
    private fun expired() = SystemClock.elapsedRealtime() >= expiresAt

    companion object {
        private var initialized = false
    }

    override fun onCreate(state: Bundle?) {
        super.onCreate(state)
        if (android.os.Build.VERSION.SDK_INT < 28 || state != null ||
            callingActivity != android.content.ComponentName(this, MainActivity::class.java) ||
            Application.getProcessName() != "$packageName:cloud_login") {
            return finish()
        }
        site = CloudLoginSite.from(intent.getStringExtra("site")) ?: return finish()
        window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
        try {
            if (!initialized) {
                WebView.setDataDirectorySuffix("cloud_login")
                initialized = true
            }
            WebView.setWebContentsDebuggingEnabled(false)
            ServiceWorkerController.getInstance().serviceWorkerWebSettings.apply {
                blockNetworkLoads = true
                allowFileAccess = false
                allowContentAccess = false
            }
            cookies = CookieManager.getInstance()
            WebStorage.getInstance().deleteAllData()
            cookies!!.removeAllCookies {
                if (!closing && !isFinishing && !isDestroyed) {
                    try {
                        open()
                    } catch (_: RuntimeException) {
                        unavailable()
                    }
                }
            }
            timer.postDelayed({ finish() }, 300_000)
        } catch (_: RuntimeException) {
            unavailable()
        }
    }

    @SuppressLint("SetJavaScriptEnabled")
    private fun open() {
        val web = WebView(this)
        page = web
        web.isSaveEnabled = false
        web.filterTouchesWhenObscured = true
        web.importantForAutofill = View.IMPORTANT_FOR_AUTOFILL_NO_EXCLUDE_DESCENDANTS
        web.clearCache(true)
        cookies!!.setAcceptThirdPartyCookies(web, false)
        web.settings.apply {
            allowFileAccess = false
            allowContentAccess = false
            @Suppress("DEPRECATION")
            setAllowFileAccessFromFileURLs(false)
            @Suppress("DEPRECATION")
            setAllowUniversalAccessFromFileURLs(false)
            mixedContentMode = WebSettings.MIXED_CONTENT_NEVER_ALLOW
            cacheMode = WebSettings.LOAD_NO_CACHE
            safeBrowsingEnabled = true
            setGeolocationEnabled(false)
            setSupportMultipleWindows(true)
            javaScriptCanOpenWindowsAutomatically = false
            domStorageEnabled = true
            javaScriptEnabled = true
            useWideViewPort = false
            loadWithOverviewMode = false
            builtInZoomControls = true
            displayZoomControls = false
            userAgentString = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) " +
                "AppleWebKit/537.36 (KHTML, like Gecko) Chrome/130.0.0.0 Safari/537.36"
        }
        web.setDownloadListener { _, _, _, _, _ -> }
        web.webViewClient = object : WebViewClient() {
            override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest) =
                closing || expired() || !site.allows(request.url.toString(), request.isForMainFrame)

            override fun shouldInterceptRequest(view: WebView, request: WebResourceRequest): WebResourceResponse? {
                if (!closing && !expired() && site.allows(request.url.toString(), request.isForMainFrame)) return null
                return WebResourceResponse("text/plain", "UTF-8", 403, "Blocked",
                    emptyMap(), ByteArrayInputStream(ByteArray(0)))
            }

            override fun onPageStarted(view: WebView, url: String?, icon: Bitmap?) {
                view.visibility = View.INVISIBLE
                if (!site.allows(url, true)) {
                    view.stopLoading()
                    unavailable()
                    return
                }
                loading = true
                val id = ++loadId
                timer.postDelayed({
                    if (id == loadId && loading) failed("登录表单加载超时，请检查网络后重试。")
                }, 30_000)
            }

            override fun onPageFinished(view: WebView, url: String?) {
                if (loading && site.allows(url, true)) {
                    showForm(view, loadId)
                }
            }

            override fun onRenderProcessGone(view: WebView, detail: RenderProcessGoneDetail): Boolean {
                if (page === view) {
                    page = null
                    (view.parent as? LinearLayout)?.removeView(view)
                    view.destroy()
                    unavailable()
                }
                return true
            }

            override fun onReceivedError(view: WebView, request: WebResourceRequest, error: WebResourceError) {
                if (isLoginDocument(request)) {
                    failed(when (error.errorCode) {
                        ERROR_HOST_LOOKUP -> "无法解析登录站点，请检查网络或 DNS。"
                        ERROR_TIMEOUT -> "连接登录站点超时，请稍后重试。"
                        ERROR_FAILED_SSL_HANDSHAKE -> "无法建立安全连接，请检查系统时间和网络。"
                        else -> "无法连接登录站点，请检查网络后重试。"
                    })
                }
            }

            override fun onReceivedHttpError(view: WebView, request: WebResourceRequest, error: WebResourceResponse) {
                if (isLoginDocument(request)) failed("登录站点返回 HTTP ${error.statusCode}，请稍后重试。")
            }
        }
        val column = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            setOnApplyWindowInsetsListener { view, insets ->
                @Suppress("DEPRECATION")
                view.setPadding(insets.systemWindowInsetLeft, insets.systemWindowInsetTop,
                    insets.systemWindowInsetRight, insets.systemWindowInsetBottom)
                insets
            }
        }
        column.addView(TextView(this).apply {
            text = "  ${site.host} · 官方登录 · 5 分钟后关闭"
            textSize = 15f
        })
        status = TextView(this).apply {
            textSize = 15f
            setPadding(28, 28, 28, 28)
        }
        column.addView(status)
        retry = Button(this).apply {
            text = "重新加载登录表单"
            setOnClickListener { load(web) }
        }
        column.addView(retry)
        column.addView(web, LinearLayout.LayoutParams(-1, 0, 1f))
        column.addView(LinearLayout(this).apply {
            addView(Button(context).apply {
                text = "取消"
                setOnClickListener { finish() }
            })
            confirmButton = Button(context).apply {
                text = "登录完成，允许本次使用"
                filterTouchesWhenObscured = true
                setOnClickListener { confirm(web) }
            }
            addView(confirmButton, LinearLayout.LayoutParams(0, -2, 1f))
        })
        setContentView(column)
        load(web)
    }

    private fun isLoginDocument(request: WebResourceRequest) =
        request.isForMainFrame || (request.url.host == site.formHost &&
            request.url.path == "/cas/custom/login")

    private fun load(web: WebView) {
        if (closing || expired()) return finish()
        web.visibility = View.INVISIBLE
        confirmButton.isEnabled = false
        status.text = "正在加载官方登录表单…"
        status.visibility = View.VISIBLE
        retry.visibility = View.GONE
        web.loadUrl(site.home)
    }

    private fun failed(message: String) {
        if (closing || isDestroyed) return
        ++loadId
        loading = false
        page?.visibility = View.INVISIBLE
        confirmButton.isEnabled = false
        status.text = message
        status.visibility = View.VISIBLE
        retry.visibility = View.VISIBLE
    }

    private fun showForm(web: WebView, id: Int) {
        if (closing || expired() || page !== web || !loading || id != loadId ||
            !site.allows(web.url, true)) return
        web.evaluateJavascript(site.panelScript()) { ready ->
            if (closing || expired() || page !== web || !loading || id != loadId) return@evaluateJavascript
            if (ready == "true" && site.allows(web.url, true)) {
                loading = false
                status.visibility = View.GONE
                confirmButton.isEnabled = true
                web.visibility = View.VISIBLE
            } else {
                timer.postDelayed({ showForm(web, id) }, 400)
            }
        }
    }

    override fun onPause() {
        page?.onPause()
        super.onPause()
    }

    override fun onResume() {
        super.onResume()
        // Handler delays use uptime and do not include time spent asleep.
        if (expired()) finish() else if (!closing) page?.onResume()
    }

    private fun confirm(web: WebView) {
        if (closing || page !== web) return
        if (expired()) return finish()
        if (!site.allows(web.url, true)) return unavailable()
        val target = "https://${site.apiHost}/1/clouddrive/file/download"
        val session = cookies?.getCookie(target).orEmpty().split(';').map { it.trim() }
            .filter { it.substringBefore('=') in setOf("__pus", "__puus", "__uid") }
        if (!listOf("__pus", "__puus").all { name ->
                session.count { it.startsWith("$name=") && it.length > name.length + 1 } == 1
            } || session.sumOf { it.length } > 8184) {
            prompt?.dismiss()
            prompt = AlertDialog.Builder(this).setMessage("还没确认登录，请在官方页面完成验证后重试。")
                .setPositiveButton("知道了", null).show()
            return
        }
        setResult(RESULT_OK, Intent().putExtra("session", session.joinToString("; ")))
        finish()
    }

    private fun unavailable() {
        if (closing || isDestroyed) return
        setResult(RESULT_FIRST_USER)
        finish()
    }

    override fun finish() {
        closing = true
        super.finish()
    }

    override fun onDestroy() {
        closing = true
        timer.removeCallbacksAndMessages(null)
        prompt?.dismiss()
        prompt = null
        page?.let {
            (it.parent as? LinearLayout)?.removeView(it)
            it.stopLoading()
            it.clearHistory()
            it.clearCache(true)
            it.destroy()
        }
        page = null
        cookies?.let { jar ->
            WebStorage.getInstance().deleteAllData()
            jar.removeAllCookies { jar.flush() }
        }
        super.onDestroy()
    }
}
