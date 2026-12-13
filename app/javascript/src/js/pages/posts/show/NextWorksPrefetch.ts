import Navigation from "./Navigation";
import { restorePreview, restoreVideoPoster, warmPreview } from "@/utility/MediaPrefetch";

export default function prefetchNextWorks (): void {
  const image = document.querySelector<HTMLImageElement>("#image-container img#image");
  if (image) restorePreview(image);
  const video = document.querySelector<HTMLVideoElement>("#image-container video");
  if (video) restoreVideoPoster(video);
  const connection = (navigator as Navigator & { connection?: { saveData?: boolean; effectiveType?: string } }).connection;
  if (connection?.saveData || connection?.effectiveType?.endsWith("2g")) return;
  const abort = new AbortController();
  window.addEventListener("pagehide", () => abort.abort(), { once: true });
  let started = false;
  async function warm (): Promise<void> {
    if (started || document.hidden || !navigator.onLine) return;
    started = true;
    let href = Navigation.nextHref();
    const visited = new Set<string>([location.href]);
    for (let index = 0; index < 3 && href && !abort.signal.aborted; index++) {
      const url = new URL(href, location.href);
      if (url.origin !== location.origin || visited.has(url.href)) return;
      visited.add(url.href);
      const response = await fetch(url.href, { headers: { "X-Gallery-Prefetch": "1" }, signal: abort.signal, redirect: "error" });
      if (!response.ok) return;
      const template = document.createElement("template");
      template.innerHTML = await response.text();
      const media = template.content.querySelector("#image-container");
      const source = media?.querySelector('source[type="image/webp"]')?.getAttribute("srcset")
        || media?.querySelector("img#image")?.getAttribute("src")
        || media?.querySelector("video")?.getAttribute("poster");
      if (source) {
        try {
          await warmPreview(new URL(source, url).href, abort.signal);
        } catch {
          if (abort.signal.aborted) return;
        }
      }
      href = undefined;
      for (const selector of [".search-seq-nav", ".paginator", ".pool-nav li.pool-selected-true, .set-nav li.set-selected-true"]) {
        const anchor = [...template.content.querySelectorAll(selector)]
          .flatMap(container => [...container.querySelectorAll<HTMLAnchorElement>('a[rel~="next"]')])[0];
        if (anchor) {
          href = new URL(anchor.getAttribute("href")!, url).href;
          break;
        }
      }
    }
  }
  const start = () => {
    if (image && !(image.complete && image.naturalWidth)) return;
    void warm().catch(() => { /* Speculation must never block actual navigation. */ });
  };
  image?.addEventListener("load", start, { once: true });
  document.addEventListener("visibilitychange", start);
  start();
}
