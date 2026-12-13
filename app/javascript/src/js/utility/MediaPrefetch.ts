const PREFIX = "media-prefetch-v1:";
const MAX_BYTES = 3 * 1024 * 1024;

function key (url: string): string {
  return PREFIX + document.body.dataset.userId + ":" + new URL(url, location.href).href;
}

function cachedKeys (): string[] {
  return Array.from({ length: sessionStorage.length }, (_, index) => sessionStorage.key(index))
    .filter((name): name is string => !!name?.startsWith(PREFIX));
}

export function restorePreview (image: HTMLImageElement): void {
  const picture = image.closest("picture");
  const source = picture?.querySelector<HTMLSourceElement>('source[type="image/webp"], source[type="image/jpeg"]');
  const original = source?.srcset || image.getAttribute("src");
  if (!original) return;
  try {
    const cached = sessionStorage.getItem(key(original));
    if (!cached?.startsWith("data:image/")) return;
    if (source) source.srcset = cached;
    const fallback = image.getAttribute("src");
    image.src = cached;
    image.addEventListener("error", () => {
      if (image.getAttribute("src") !== cached) return;
      try { sessionStorage.removeItem(key(original)); } catch { /* Storage may be disabled. */ }
      if (source) source.srcset = original;
      if (fallback) image.src = fallback;
    }, { once: true });
  } catch {
    // Storage can be unavailable in private browsing.
  }
}

export function restoreVideoPoster (video: HTMLVideoElement): void {
  const original = video.getAttribute("poster");
  if (!original) return;
  try {
    const cached = sessionStorage.getItem(key(original));
    if (cached?.startsWith("data:image/")) video.poster = cached;
  } catch { /* A missing cache must not prevent video playback. */ }
}

export async function warmPreview (url: string, signal: AbortSignal): Promise<void> {
  const target = new URL(url, location.href);
  if (target.origin !== location.origin) return;
  try {
    if (sessionStorage.getItem(key(url))) return;
  } catch { /* Fetching still warms the server cache. */ }
  const response = await fetch(target.href, { signal, redirect: "error", priority: "low" });
  if (!response.ok || !response.headers.get("content-type")?.startsWith("image/")) return;
  const blob = await response.blob();
  if (blob.size > MAX_BYTES || signal.aborted) return;
  const data = await new Promise<string>((resolve, reject) => {
    const reader = new FileReader();
    reader.onload = () => resolve(String(reader.result));
    reader.onerror = reject;
    reader.readAsDataURL(blob);
  });
  if (signal.aborted) return;
  try {
    // Retain a bounded set within this tab and signed-in account.
    while (cachedKeys().length >= 320) {
      const oldest = cachedKeys()[0];
      if (!oldest) break;
      sessionStorage.removeItem(oldest);
    }
    for (;;) {
      try {
        sessionStorage.setItem(key(url), data);
        break;
      } catch {
        const oldest = cachedKeys()[0];
        if (!oldest) break;
        sessionStorage.removeItem(oldest);
      }
    }
  } catch {
    // Full storage must never interrupt navigation.
  }
}
