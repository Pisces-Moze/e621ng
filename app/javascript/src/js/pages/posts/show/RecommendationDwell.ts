const MAX_DWELL_MS = 120_000;

export default function trackRecommendationDwell (): void {
  const container = document.getElementById("image-container");
  const token = container?.dataset.dwellToken;
  const url = container?.dataset.dwellUrl;
  const csrf = document.querySelector<HTMLMetaElement>('meta[name="csrf-token"]')?.content;
  if (!container || !token || !url || !csrf) return;

  let lastTick = performance.now();
  let lastActivity = lastTick;
  let milliseconds = 0;
  let reported = 0;
  let viewing = false;
  let readySource = "";

  function sample (): void {
    const now = performance.now();
    const media = container?.querySelector<HTMLImageElement | HTMLVideoElement>("#image");
    const ready = media instanceof HTMLImageElement ? media.complete && media.naturalWidth > 0 :
      media instanceof HTMLVideoElement && media.readyState >= HTMLMediaElement.HAVE_CURRENT_DATA && !media.error;
    const playing = media instanceof HTMLVideoElement && !media.paused && !media.ended;
    const source = ready ? media.currentSrc || media.src : "";
    if (viewing && source === readySource) {
      milliseconds = Math.min(MAX_DWELL_MS, milliseconds + Math.min(now - lastTick, 1_500));
    }
    if (source && source !== readySource) lastActivity = now;
    readySource = source;
    lastTick = now;
    const bounds = media?.getBoundingClientRect();
    viewing = document.visibilityState === "visible" && ready && (playing || now - lastActivity < 45_000) &&
      (media?.checkVisibility?.({ visibilityProperty: true }) ?? (!!media && getComputedStyle(media).visibility === "visible")) && !!bounds &&
      bounds.bottom > 0 && bounds.top < window.innerHeight && bounds.right > 0 && bounds.left < window.innerWidth;
  }

  function report (minimum: number): void {
    const duration = Math.floor(milliseconds);
    if (duration < minimum || duration <= reported) return;
    reported = duration;
    void fetch(url!, {
      method: "POST",
      keepalive: true,
      headers: { "Content-Type": "application/json", "X-CSRF-Token": csrf! },
      body: JSON.stringify({ token, milliseconds: duration }),
    }).then(response => {
      if (!response.ok && reported === duration) reported = 0;
    }).catch(() => {
      if (reported === duration) reported = 0;
    });
  }

  for (const event of ["pointerdown", "keydown", "scroll"]) {
    window.addEventListener(event, () => { lastActivity = performance.now(); }, { passive: true });
  }
  window.setInterval(() => {
    sample();
    if (milliseconds - reported >= 12_000) report(12_000);
  }, 1_000);
  document.addEventListener("visibilitychange", () => {
    sample();
    if (document.hidden) report(3_000);
    else lastActivity = performance.now();
  });
  window.addEventListener("pagehide", () => {
    sample();
    viewing = false;
    report(250);
  });
  container.addEventListener("load", sample, true);
  container.addEventListener("loadeddata", sample, true);
  sample();
}
