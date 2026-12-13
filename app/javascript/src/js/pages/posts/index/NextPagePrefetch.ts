import Blacklist from "@/core/blacklist";
import PostCache from "@/models/PostCache";
import { restorePreview, warmPreview } from "@/utility/MediaPrefetch";

export default function prefetchNextPage (): void {
  const images = [...document.querySelectorAll<HTMLImageElement>(".post-index-gallery article.thumbnail img")];
  images.forEach(restorePreview);
  const next = document.querySelector<HTMLAnchorElement>(".post-index-gallery a#paginator-next");
  if (!next || next.origin !== window.location.origin) return;

  const connection = (navigator as Navigator & { connection?: { saveData?: boolean; effectiveType?: string } }).connection;
  if (connection?.saveData || connection?.effectiveType?.endsWith("2g")) return;

  let queued = false;
  const observer = typeof IntersectionObserver === "undefined"
    ? undefined
    : new IntersectionObserver(entries => {
      if (entries.some(entry => entry.isIntersecting)) warm();
    }, { rootMargin: "360px" });

  function warm (): void {
    if (!next || queued || document.hidden || !navigator.onLine) return;
    queued = true;
    observer?.disconnect();
    const abort = new AbortController();
    const cancel = () => abort.abort();
    window.addEventListener("pagehide", cancel, { once: true });
    void warmThumbnails(next.href, abort.signal).catch(() => {
      // The real page load still works when speculative requests fail.
    }).finally(() => window.removeEventListener("pagehide", cancel));
  }

  observer?.observe(next);
  next.addEventListener("focus", warm);
  next.addEventListener("pointerenter", warm);
  const ready = () => {
    const visibleImages = images.filter(image => !image.closest(".blacklisted, .deleted"));
    if (visibleImages.length && visibleImages.every(image => image.complete && image.naturalWidth > 0)) warm();
  };
  images.forEach(image => image.addEventListener("load", ready));
  document.addEventListener("visibilitychange", ready);
  ready();
}

async function warmThumbnails (href: string, signal: AbortSignal): Promise<void> {
  const response = await fetch(href, {
    headers: { "X-Gallery-Prefetch": "1" },
    signal,
    redirect: "error",
  });
  if (!response.ok) return;

  // A template parses the markup without loading its images or executing scripts.
  const template = document.createElement("template");
  template.innerHTML = await response.text();
  const filters = Object.values(Blacklist.filters).filter(filter => filter.enabled);
  const urls = new Set<string>();
  for (const article of template.content.querySelectorAll<HTMLElement>(".post-index-gallery .posts-container article.thumbnail")) {
    if (article.matches(".deleted, .blacklisted")) continue;
    const post = filters.length ? PostCache.fromThumbnail($(article)) : null;
    if (filters.length && (!post || filters.some(filter => filter.test(post)))) continue;
    const picture = article.querySelector("a.thm-link picture");
    const src = picture?.querySelector('source[type="image/webp"]')?.getAttribute("srcset")
      || picture?.querySelector("img")?.getAttribute("src");
    if (!src) continue;
    const url = new URL(src, href);
    if (url.origin !== window.location.origin) continue;
    urls.add(url.href);
  }

  const previews = [...urls];
  async function worker (): Promise<void> {
    while (previews.length && !signal.aborted) {
      const url = previews.shift()!;
      try {
        await warmPreview(url, signal);
      } catch {
        if (signal.aborted) return;
      }
    }
  }
  await Promise.all([worker(), worker()]);
}
