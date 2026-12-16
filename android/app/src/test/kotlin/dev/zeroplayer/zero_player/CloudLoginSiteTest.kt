package dev.zeroplayer.zero_player

import org.junit.Assert.*
import org.junit.Test

class CloudLoginSiteTest {
    @Test fun verificationResourcesCannotBeOpenedAsPages() {
        for (site in CloudLoginSite.entries) {
            for (host in listOf(site.formHost, "gd0da3.captcha-open.aliyuncs.com",
                "upload.captcha-open.aliyuncs.com", "cloudauth-device-dualstack.cn-shanghai.aliyuncs.com")) {
                assertTrue(site.allows("https://$host/", false))
                assertFalse(site.allows("https://$host/", true))
                assertFalse(site.allows("https://$host.example.org/", false))
            }
            assertFalse(site.allows("https://other.captcha-open.aliyuncs.com/", false))
            assertFalse(site.allows("https://g.alicdn.com/banner.webp?size=large", false))
            assertFalse(site.allows("https://g.alicdn.com/movie.mp4", false))
            assertTrue(site.allows("https://g.alicdn.com/login.js", false))
        }
    }

    @Test fun onlyTheFixedDriveCanOpenAsAPage() {
        assertNull(CloudLoginSite.from("https://example.org"))
        for (site in CloudLoginSite.entries) {
            assertTrue(site.allows(site.home, true))
            assertTrue(site.allows("https://${site.host}/", true))
            assertFalse(site.allows("https://${site.host}/?next=other", true))
            assertFalse(site.allows("https://${site.host}/#/share", true))
            assertTrue(site.allows("https://${site.apiHost}/account/info", false))
            assertFalse(site.allows("https://${site.apiHost}/", true))
            assertFalse(site.allows("https://g.alicdn.com/app.js", true))
            assertFalse(site.allows("https://${site.host}/s/share", true))
            assertFalse(site.allows(CloudLoginSite.entries.first { it != site }.home, true))
            for (url in listOf("http://${site.host}/", "https://${site.host}.example.org/",
                    "https://${site.host}:444/", "https://user@${site.host}/",
                    "https://${site.host}\\@example.org", "https://127.0.0.1/",
                    "file:///index", "content://local", "javascript:void(0)", "intent://open")) {
                assertFalse(site.allows(url, true))
                assertFalse(site.allows(url, false))
            }
        }
    }
}
