if (window.isSecureContext && "serviceWorker" in navigator) {
  navigator.serviceWorker.register("/pwa-worker.js", { scope: "/" }).catch(error => {
    console.warn("P621 service worker registration failed:", error);
  });

  const dismissKey = "p621-pwa-install-dismissed";
  const retryAfter = 7 * 24 * 60 * 60 * 1000;
  let banner;

  function shouldShowInstall() {
    if (window.matchMedia("(display-mode: standalone)").matches || navigator.standalone === true) return false;
    try {
      return Date.now() - Number(localStorage.getItem(dismissKey)) >= retryAfter;
    } catch {
      return true;
    }
  }

  function dismissInstall() {
    try {
      localStorage.setItem(dismissKey, String(Date.now()));
    } catch {
      // The current page still closes the banner if storage is unavailable.
    }
    banner?.remove();
  }

  function showInstall(installEvent) {
    if (banner || !shouldShowInstall()) return;

    banner = document.getElementById("pwa-install-template").content.firstElementChild.cloneNode(true);
    const installButton = banner.querySelector("[data-pwa-install]");
    banner.querySelector("[data-pwa-dismiss]").addEventListener("click", dismissInstall);
    if (installEvent) {
      installButton.addEventListener("click", async () => {
        installButton.disabled = true;
        try {
          const choice = await installEvent.prompt();
          if (choice.outcome === "dismissed") dismissInstall();
          else banner.remove();
        } catch {
          dismissInstall();
        }
      }, { once: true });
    } else {
      installButton.hidden = true;
      banner.querySelector("[data-pwa-apple]").hidden = false;
    }
    document.body.append(banner);
  }

  window.addEventListener("beforeinstallprompt", event => {
    event.preventDefault();
    showInstall(event);
  });
  window.addEventListener("appinstalled", () => banner?.remove());

  const isAppleMobile = /iPhone|iPad|iPod/.test(navigator.userAgent) ||
    (navigator.platform === "MacIntel" && navigator.maxTouchPoints > 1);
  if (isAppleMobile && /Version\/[\d.]+.*Safari\//.test(navigator.userAgent)) showInstall();
}
