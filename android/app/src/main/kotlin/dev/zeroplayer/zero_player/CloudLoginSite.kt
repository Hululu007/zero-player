package dev.zeroplayer.zero_player

import java.net.URI

internal enum class CloudLoginSite(
    val home: String,
    val apiHost: String,
    val formHost: String,
    private val resources: Set<String>
) {
    quark("https://pan.quark.cn/?fr=pc&platform=pc", "drive-pc.quark.cn", "uop.quark.cn", setOf(
        "su.quark.cn", "image.quark.cn", "image.uc.cn",
        "passport.quark.cn", "account.quark.cn", "api.open.uc.cn"
    )),
    uc("https://drive.uc.cn/", "pc-api.uc.cn", "api.open.uc.cn", setOf(
        "image.uc.cn", "account.uc.cn", "passport.uc.cn",
        "broccoli.uc.cn", "upbigsubs-api.uc.cn"
    ));

    private val entry = URI(home)
    val host: String = entry.host

    fun allows(raw: String?, mainFrame: Boolean): Boolean {
        if (raw == null || raw.length > 8192 || '\\' in raw) return false
        val uri = runCatching { URI(raw) }.getOrNull() ?: return false
        val server = uri.host ?: return false
        if (uri.scheme != "https" || uri.rawUserInfo != null ||
            uri.rawAuthority !in setOf(server, "$server:443")) return false
        if (mainFrame) return server == host && uri.rawPath in setOf("", "/") &&
            uri.rawFragment.isNullOrEmpty() &&
            (uri.rawQuery.isNullOrEmpty() || uri.rawQuery == entry.rawQuery)
        if (server == "image.quark.cn" || server == "g.alicdn.com") {
            if (promotion.containsMatchIn(uri.path)) return false
        }
        return server == host || server == apiHost || server == formHost ||
            server in resources || server in verificationHosts
    }

    companion object {
        private val promotion = Regex("""\.(?:mp4|webm|mov|m3u8|webp|avif|jpe?g|gif)$""", RegexOption.IGNORE_CASE)
        // Only the resources used by the official login widgets. Never valid as a top-level page.
        private val verificationHosts = setOf(
            "g.alicdn.com", "o.alicdn.com", "at.alicdn.com", "ynuf.aliapp.org",
            "captcha.alibaba.com", "cf.aliyun.com", "static.alicaptcha.com",
            "cloudauth-device-dualstack.cn-shanghai.aliyuncs.com",
            "cloudauth-device.aliyuncs.com", "cn-shanghai.device.saf.aliyuncs.com",
            "upload.captcha-open.aliyuncs.com", "upload.captcha-open-b.aliyuncs.com",
            "gd0da3.captcha-open.aliyuncs.com", "gd0da3.captcha-open-b.aliyuncs.com",
            "gd0da3-verify.captcha-open.aliyuncs.com", "gd0da3-verify.captcha-open-b.aliyuncs.com"
        )

        fun from(id: String?) = entries.firstOrNull { it.name == id }
    }
}
