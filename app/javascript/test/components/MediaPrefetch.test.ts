import { beforeEach, expect, it, vi } from "vitest";
import { restorePreview, warmPreview } from "@/utility/MediaPrefetch";
import prefetchNextPage from "@/pages/posts/index/NextPagePrefetch";
import prefetchNextWorks from "@/pages/posts/show/NextWorksPrefetch";

vi.mock("@/core/blacklist", () => ({ default: { filters: {} } }));
vi.mock("@/pages/posts/show/Navigation", () => ({ default: { nextHref: () => "/posts/2?seq=abc" } }));

beforeEach(() => {
  vi.spyOn(document, "hidden", "get").mockReturnValue(false);
  vi.spyOn(navigator, "onLine", "get").mockReturnValue(true);
  document.body.dataset.userId = "123";
});

it("reuses a downloaded preview across navigation, including picture sources, without fetching twice", async () => {
  const fetcher = vi.fn().mockResolvedValue({
    ok: true,
    headers: new Headers({ "content-type": "image/jpeg" }),
    blob: () => Promise.resolve(new window.Blob(["preview"], { type: "image/jpeg" })),
  });
  vi.stubGlobal("fetch", fetcher);
  await warmPreview("/preview.jpg", new AbortController().signal);
  await warmPreview("/preview.jpg", new AbortController().signal);
  expect(fetcher).toHaveBeenCalledTimes(1);
  document.body.innerHTML = '<picture><source type="image/jpeg" srcset="/preview.jpg"><img src="/preview.jpg"></picture>';
  const image = document.querySelector("img")!;
  restorePreview(image);
  expect(image.src).toMatch(/^data:image\/jpeg;base64,/);
  expect(document.querySelector("source")!.srcset).toBe(image.src);
  // Cached data from another signed-in account must not be displayed.
  document.body.dataset.userId = "456";
  image.src = "/preview.jpg";
  document.querySelector("source")!.srcset = "/preview.jpg";
  restorePreview(image);
  expect(image.src).toBe(new URL("/preview.jpg", location.href).href);
});

it("waits for every current preview, then preloads the entire next page instead of only four images", async () => {
  document.body.innerHTML = '<div class="post-index-gallery"><article class="thumbnail"><img src="/current.jpg"></article>'
    + '<a id="paginator-next" href="/posts?page=2">2</a></div>';
  const current = document.querySelector("img")!;
  const complete = vi.spyOn(current, "complete", "get").mockReturnValue(false);
  vi.spyOn(current, "naturalWidth", "get").mockReturnValue(100);
  const markup = '<div class="post-index-gallery"><div class="posts-container">'
    + Array.from({ length: 8 }, (_, n) => `<article class="thumbnail"><a class="thm-link"><picture><img src="/next-${n}.jpg"></picture></a></article>`).join("")
    + "</div></div>";
  const fetcher = vi.fn().mockResolvedValue(new Response("unused"))
    .mockResolvedValueOnce(new Response(markup));
  vi.stubGlobal("fetch", fetcher);
  prefetchNextPage();
  expect(fetcher).not.toHaveBeenCalled();
  complete.mockReturnValue(true);
  current.dispatchEvent(new Event("load"));
  await vi.waitFor(() => expect(fetcher).toHaveBeenCalledTimes(9));
});

it("follows the selected set's actual next links and stops after three works", async () => {
  document.body.innerHTML = '<div id="image-container"><img id="image" src="/current.jpg"></div>';
  const image = document.querySelector("img")!;
  const complete = vi.spyOn(image, "complete", "get").mockReturnValue(false);
  vi.spyOn(image, "naturalWidth", "get").mockReturnValue(100);
  const fetcher = vi.fn(async (url: string) => {
    const id = Number(new URL(url).pathname.split("/").pop());
    return new Response('<div class="set-nav"><li class="set-selected-true">'
      + `<a rel="next" href="/posts/${id + 1}?seq=abc">next</a></li></div>`);
  });
  vi.stubGlobal("fetch", fetcher);
  prefetchNextWorks();
  expect(fetcher).not.toHaveBeenCalled();
  complete.mockReturnValue(true);
  image.dispatchEvent(new Event("load"));
  await vi.waitFor(() => expect(fetcher).toHaveBeenCalledTimes(3));
  expect(fetcher.mock.calls.map(([url]) => new URL(url).pathname)).toEqual(["/posts/2", "/posts/3", "/posts/4"]);
  for (const call of fetcher.mock.calls) {
    expect((call as unknown[])[1]).toMatchObject({ headers: { "X-Gallery-Prefetch": "1" } });
  }
});

it("restores previews on the final gallery page even without a next-page link", () => {
  sessionStorage.setItem("media-prefetch-v1:123:" + new URL("/last.jpg", location.href).href, "data:image/jpeg;base64,YQ==");
  document.body.innerHTML = '<div class="post-index-gallery"><article class="thumbnail"><img src="/last.jpg"></article></div>';
  prefetchNextPage();
  expect(document.querySelector("img")!.src).toBe("data:image/jpeg;base64,YQ==");
});
