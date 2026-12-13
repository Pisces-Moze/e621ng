import { afterEach, expect, it, vi } from "vitest";
import startThumbnailLoading from "@/components/ThumbnailLoading";
import prefetchNextPage from "@/pages/posts/index/NextPagePrefetch";

vi.mock("@/core/blacklist", () => ({ default: { filters: {} } }));

afterEach(() => {
  vi.useRealTimers();
  vi.restoreAllMocks();
  vi.unstubAllGlobals();
  document.body.replaceChildren();
  document.querySelector('link[rel="prefetch"]')?.remove();
});

it("prioritizes a focused thumbnail and retries a failed format with the fallback source", () => {
  vi.useFakeTimers();
  vi.spyOn(document, "hidden", "get").mockReturnValue(false);
  vi.spyOn(navigator, "onLine", "get").mockReturnValue(true);
  document.body.innerHTML = '<article class="thumbnail"><a class="thm-link"><picture>' +
    '<source type="image/webp" srcset="/sample.webp"><img src="/sample.jpg" loading="lazy">' +
    "</picture></a></article>";
  const link = document.querySelector("a")!;
  const image = document.querySelector("img")!;
  vi.spyOn(image, "getBoundingClientRect").mockReturnValue(new DOMRect(10, 10, 50, 50));
  startThumbnailLoading();
  link.dispatchEvent(new Event("focusin", { bubbles: true }));
  expect(image.fetchPriority).toBe("high");
  expect(image.loading).toBe("eager");

  for (const delay of [2_000, 8_500, 65_500]) {
    image.dispatchEvent(new Event("error"));
    vi.advanceTimersByTime(delay);
  }
  expect(image.src).toContain("/sample.jpg?_thumb_retry=");
  expect(document.querySelector("source")).toBeNull();
  image.dispatchEvent(new Event("error"));
  const retry = document.querySelector<HTMLButtonElement>(".thumbnail-retry");
  expect(retry?.textContent).toBe("重试缩略图");
  retry?.click();
  image.dispatchEvent(new Event("load"));
  expect(image.dataset.thumbnailFailed).toBeUndefined();
  expect(document.querySelector(".thumbnail-retry")).toBeNull();
});

it("advances a queued retry when a failed thumbnail enters the focus area", () => {
  vi.useFakeTimers();
  vi.spyOn(document, "hidden", "get").mockReturnValue(false);
  vi.spyOn(navigator, "onLine", "get").mockReturnValue(true);
  document.body.innerHTML = '<article class="thumbnail"><a class="thm-link"><picture>' +
    '<img src="/focused.jpg"></picture></a></article>';
  const image = document.querySelector("img")!;
  const bounds = vi.spyOn(image, "getBoundingClientRect").mockReturnValue(new DOMRect(10, 10, 50, 50));
  startThumbnailLoading();
  image.dispatchEvent(new Event("error"));
  bounds.mockReturnValue(new DOMRect(10, innerHeight / 2, 50, 50));
  image.closest("a")!.dispatchEvent(new Event("focusin", { bubbles: true }));
  vi.advanceTimersByTime(400);
  expect(image.src).toContain("/focused.jpg?_thumb_retry=");
});

it("fetches the next page once and warms only its same-origin thumbnails", async () => {
  vi.spyOn(document, "hidden", "get").mockReturnValue(false);
  vi.spyOn(navigator, "onLine", "get").mockReturnValue(true);
  const markup = '<div class="post-index-gallery"><div class="posts-container">' +
    '<article class="thumbnail"><a class="thm-link"><picture><img src="/preview.jpg"></picture></a></article>' +
    '<article class="thumbnail"><a class="thm-link"><picture><img src="https://other.example/preview.jpg"></picture></a></article>' +
    "</div></div>";
  const load = vi.fn().mockResolvedValueOnce(new Response(markup)).mockResolvedValueOnce(new Response("image"));
  vi.stubGlobal("fetch", load);
  document.body.innerHTML = '<div class="post-index-gallery"><a id="paginator-next" href="/posts?page=b14">Next</a></div>';
  prefetchNextPage();
  const next = document.querySelector("a")!;
  next.dispatchEvent(new Event("focus"));
  next.dispatchEvent(new Event("pointerenter"));
  await vi.waitFor(() => expect(load).toHaveBeenCalledTimes(2));
  expect(load.mock.calls[0][0]).toBe(next.href);
  expect(load.mock.calls[0][1].headers).toEqual({ "X-Gallery-Prefetch": "1" });
  expect(load.mock.calls[1][0]).toBe(new URL("/preview.jpg", location.href).href);
});
