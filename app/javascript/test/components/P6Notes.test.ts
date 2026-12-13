import { expect, it, vi } from "vitest";
import { loadWorkNotes, noteImageFrame } from "../../../../frontend/p6-douyin/src/p6/note-data";

it("positions notes on the painted image rather than its letterbox", () => {
  const frame = noteImageFrame({ left: 10, top: 20, width: 400, height: 800 }, { left: 10, top: 20 },
    { width: 1000, height: 1000 }, "contain");
  expect(frame).toEqual({ left: 0, top: 200, width: 400, height: 400 });
});

it("keeps original-image coordinates aligned while a tall image scrolls", () => {
  expect(noteImageFrame({ left: 10, top: -400, width: 400, height: 1600 }, { left: 10, top: 0 },
    { width: 1000, height: 4000 }, "fill")).toEqual({ left: 0, top: -400, width: 400, height: 1600 });
});

it("rejects stale responses for another file or work and never fetches foreign annotation URLs", async () => {
  const fetcher = vi.fn().mockResolvedValue(new Response(JSON.stringify({ post_id: 1, md5: "old", notes: [] })));
  vi.stubGlobal("fetch", fetcher);
  await expect(loadWorkNotes("/p6-feed/1/annotations", "new", new AbortController().signal)).rejects.toThrow(/身份/);
  await expect(loadWorkNotes("https://elsewhere.example/p6-feed/1/annotations", "new", new AbortController().signal)).rejects.toThrow(/地址/);
  expect(fetcher).toHaveBeenCalledTimes(1);
});
