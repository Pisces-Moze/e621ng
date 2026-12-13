import { afterEach, expect, it, vi } from "vitest";
import trackRecommendationDwell from "@/pages/posts/show/RecommendationDwell";

afterEach(() => {
  vi.useRealTimers();
  vi.restoreAllMocks();
  vi.unstubAllGlobals();
  document.body.replaceChildren();
  document.querySelector('meta[name="csrf-token"]')?.remove();
});

it("starts counting at successful load even when the original takes over 45 seconds", () => {
  vi.useFakeTimers({ toFake: ["setInterval", "clearInterval", "performance"] });
  vi.spyOn(document, "visibilityState", "get").mockReturnValue("visible");
  const send = vi.fn().mockResolvedValue({ ok: true });
  vi.stubGlobal("fetch", send);
  document.head.insertAdjacentHTML("beforeend", '<meta name="csrf-token" content="test">');
  document.body.innerHTML = '<div id="image-container" data-dwell-token="signed" data-dwell-url="/recommendations/dwell">' +
    '<img id="image" src="/sample.jpg"></div>';
  const image = document.querySelector("img")!;
  const complete = vi.spyOn(image, "complete", "get").mockReturnValue(false);
  const width = vi.spyOn(image, "naturalWidth", "get").mockReturnValue(0);
  vi.spyOn(image, "getBoundingClientRect").mockReturnValue(new DOMRect(10, 10, 50, 50));
  image.checkVisibility = () => true;
  trackRecommendationDwell();

  vi.advanceTimersByTime(50_000);
  expect(send).not.toHaveBeenCalled();
  complete.mockReturnValue(true);
  width.mockReturnValue(80);
  image.dispatchEvent(new Event("load"));
  vi.advanceTimersByTime(800);
  window.dispatchEvent(new Event("pagehide"));
  expect(send).toHaveBeenCalledTimes(1);
  expect(JSON.parse(send.mock.calls[0][1].body).milliseconds).toBe(800);
});
