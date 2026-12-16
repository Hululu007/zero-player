package dev.zeroplayer.zero_player

// Keep the provider's outer page for its cross-origin login callback. Only style
// that shell and select the phone tab. The app never accesses the form document.
internal fun CloudLoginSite.panelScript(): String {
    val quark = this == CloudLoginSite.quark
    val selector = if (quark) "[class*='LoginComponent--modal--']" else ".login-component-modal"
    val tab = if (quark) "[class*='LoginComponent--other-mode-item--']" else ".iframe-tab .header-tab"
    val label = if (quark) "手机登录" else "短信验证"
    return """
        (() => {
          if (location.origin !== "https://$host" || location.pathname !== "/") return false;
          const box = document.querySelector("$selector");
          if (!box || !document.body.contains(box)) return false;
          if (!box.hasAttribute('data-zp-panel')) {
            const phone = Array.from(box.querySelectorAll("$tab"))
                .find(t => t.textContent.trim() === "$label");
            if (!phone) return false;
            box.setAttribute('data-zp-panel', '');
            for (let p = box.parentElement; p && p !== document.body; p = p.parentElement) {
              p.setAttribute('data-zp-shell', '');
            }
            const style = document.createElement('style');
            style.textContent = `
              html, body { min-width:0!important; width:100%!important; margin:0!important;
                height:auto!important; overflow:auto!important; background:white!important }
              body > :not([data-zp-shell]):not([data-zp-panel]),
              [data-zp-shell] > :not([data-zp-shell]):not([data-zp-panel]) { display:none!important }
              [data-zp-shell] { display:contents!important }
              [data-zp-panel] { margin:8px auto!important; transform:none!important }
            `;
            document.head.appendChild(style);
            const fit = () => {
              if (!box.isConnected) return;
              box.style.zoom = Math.min(1, innerWidth / Math.max(1, box.offsetWidth));
            };
            fit();
            window.addEventListener('resize', fit);
            phone.click();
          }
          const frame = Array.from(box.querySelectorAll('iframe')).find(f => {
            const u = new URL(f.src, location.href);
            return u.origin === "https://$formHost" && u.pathname === '/cas/custom/login';
          });
          if (!frame || frame.offsetHeight < 80) return false;
          const r = frame.getBoundingClientRect();
          return r.left >= -1 && r.right <= innerWidth + 1 && r.width > 100 &&
            getComputedStyle(box.parentElement).display === 'contents';
        })()
    """.trimIndent()
}
