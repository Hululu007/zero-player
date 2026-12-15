package dev.zeroplayer.zero_player

import java.net.URI

internal enum class CloudLoginSite(
    val home: String,
    val apiHost: String,
    private val resources: Set<String>
) {
    quark("https://pan.quark.cn/?fr=pc&platform=pc", "drive-pc.quark.cn", setOf(
        "uop.quark.cn", "su.quark.cn", "image.quark.cn", "image.uc.cn",
        "passport.quark.cn", "account.quark.cn", "api.open.uc.cn"
    )),
    uc("https://drive.uc.cn/", "pc-api.uc.cn", setOf(
        "api.open.uc.cn", "image.uc.cn", "account.uc.cn", "passport.uc.cn",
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
        return server == host || server == apiHost || server in resources ||
            server in setOf("g.alicdn.com", "o.alicdn.com", "ynuf.aliapp.org",
                "captcha.alibaba.com", "cf.aliyun.com", "static.alicaptcha.com")
    }

    companion object {
        fun from(id: String?) = entries.firstOrNull { it.name == id }
    }
}
