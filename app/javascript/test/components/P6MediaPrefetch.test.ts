import { beforeEach, expect, it, vi } from "vitest";

beforeEach(() => {
  vi.spyOn(document, "hidden", "get").mockReturnValue(false);
  vi.spyOn(navigator, "onLine", "get").mockReturnValue(true);
  Object.defineProperty(URL, "createObjectURL", { configurable: true, writable: true, value: vi.fn(() => "blob:prefetched-media") });
  Object.defineProperty(URL, "revokeObjectURL", { configurable: true, writable: true, value: vi.fn() });
});

it("preloads media bytes in order and reuses them for relative and absolute URLs", async () => {
  const { createMediaPrefetcher, cachedMediaUrl } = await import("../../../../frontend/p6-douyin/src/p6/prefetch");
  const fetcher = vi.fn().mockImplementation(() => Promise.resolve(new Response("cached", { headers: { "content-type": "image/jpeg" } })));
  vi.stubGlobal("fetch", fetcher);
  const prefetch = createMediaPrefetcher();
  await prefetch.warm(["/two.jpg", "/three.jpg", "/four.jpg"]);
  expect(fetcher.mock.calls.map(([url]) => new URL(url).pathname)).toEqual(["/two.jpg", "/three.jpg", "/four.jpg"]);
  expect(cachedMediaUrl("/two.jpg")).toBe("blob:prefetched-media");
  expect(cachedMediaUrl(new URL("/two.jpg", location.href).href)).toBe("blob:prefetched-media");
  await prefetch.warm(["/three.jpg", "/four.jpg"]);
  expect(fetcher).toHaveBeenCalledTimes(3);
  expect(fetcher.mock.calls[0][1].priority).toBe("low");
});

it("caches videos, skips failed media and does not download oversized originals or external URLs", async () => {
  const { createMediaPrefetcher, cachedMediaUrl } = await import("../../../../frontend/p6-douyin/src/p6/prefetch");
  const fetcher = vi.fn()
    .mockResolvedValueOnce(new Response("failed", { status: 503 }))
    .mockResolvedValueOnce(new Response("huge", { headers: { "content-type": "video/webm", "content-length": String(40 * 1024 * 1024) } }))
    .mockResolvedValueOnce(new Response("video", { headers: { "content-type": "video/webm" } }));
  vi.stubGlobal("fetch", fetcher);
  await createMediaPrefetcher().warm(["/failed.jpg", "/huge.webm", "/sample.webm", "https://external.example/preview.jpg"]);
  expect(fetcher).toHaveBeenCalledTimes(3);
  expect(cachedMediaUrl("/huge.webm")).toBeUndefined();
  expect(cachedMediaUrl("/sample.webm")).toBe("blob:prefetched-media");
});

it("cancels obsolete windows and does not start speculation while hidden", async () => {
  const { createMediaPrefetcher, cachedMediaUrl } = await import("../../../../frontend/p6-douyin/src/p6/prefetch");
  let finish: (value: Response) => void;
  const fetcher = vi.fn().mockImplementationOnce(() => new Promise<Response>(resolve => { finish = resolve; }))
    .mockResolvedValue(new Response("fresh", { headers: { "content-type": "image/jpeg" } }));
  vi.stubGlobal("fetch", fetcher);
  const prefetch = createMediaPrefetcher();
  const stale = prefetch.warm(["/old.jpg", "/never.jpg"]);
  await prefetch.warm(["/new.jpg"]);
  finish!(new Response("stale", { headers: { "content-type": "image/jpeg" } }));
  await stale;
  expect(cachedMediaUrl("/old.jpg")).toBeUndefined();
  expect(cachedMediaUrl("/new.jpg")).toBe("blob:prefetched-media");
  expect(fetcher).toHaveBeenCalledTimes(2);
  vi.spyOn(document, "hidden", "get").mockReturnValue(true);
  await prefetch.warm(["/hidden.jpg"]);
  expect(fetcher).toHaveBeenCalledTimes(2);
});
