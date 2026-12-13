import { mount, flushPromises } from "@vue/test-utils";
import { expect, it, vi } from "vitest";
import NoteOverlay from "../../../../frontend/p6-douyin/src/p6/note-overlay.vue";

it("aligns selectable translations with the painted image and pauses reading only while open", async () => {
  vi.spyOn(document, "hidden", "get").mockReturnValue(false);
  vi.stubGlobal("ResizeObserver", class { observe () {} disconnect () {} });
  const host = document.createElement("div");
  document.body.append(host);
  host.getBoundingClientRect = () => ({ left: 10, top: 20, width: 400, height: 800 }) as DOMRect;
  const image = document.createElement("img");
  image.style.objectFit = "contain";
  image.getBoundingClientRect = host.getBoundingClientRect;
  vi.stubGlobal("fetch", vi.fn().mockResolvedValue(new Response(JSON.stringify({
    post_id: 1, md5: "same", width: 1000, height: 1000, pending: false,
    notes: [{ id: 2, upstream_id: 488367, post_id: 1, x: 100, y: 200, width: 300, height: 100,
      body: "Translation", html: '<p>Translation <a href="/posts/5944845">post #5944845</a></p>' }],
  }))));
  const wrapper = mount(NoteOverlay, { attachTo: host, props: {
    endpoint: "/p6-feed/1/annotations", md5: "same", active: true, image,
  } });
  wrapper.element.parentElement!.getBoundingClientRect = host.getBoundingClientRect;
  await flushPromises();
  const box = wrapper.get(".p6-note-box");
  expect(box.attributes("style")).toContain("left: 40px");
  expect(box.attributes("style")).toContain("top: 280px");
  await box.trigger("click");
  expect(wrapper.get('[role="dialog"]').text()).toContain("Translation");
  expect(wrapper.get("a").attributes("href")).toBe("/posts/5944845");
  expect(wrapper.emitted("reading")?.at(-1)).toEqual([true]);
  await wrapper.get('[aria-label="关闭译注"]').trigger("click");
  expect(wrapper.emitted("reading")?.at(-1)).toEqual([false]);
  await wrapper.setProps({ active: false });
  expect(wrapper.find(".p6-note-box").exists()).toBe(false);
  wrapper.unmount();
});

it("discards an old work's delayed annotations after changing to another gallery image", async () => {
  vi.spyOn(document, "hidden", "get").mockReturnValue(false);
  let finish!: (value: Response) => void;
  vi.stubGlobal("fetch", vi.fn().mockImplementationOnce(() => new Promise(resolve => { finish = resolve; }))
    .mockResolvedValue(new Response(JSON.stringify({ post_id: 3, md5: "new", width: 100, height: 100, notes: [], pending: false }))));
  const wrapper = mount(NoteOverlay, { props: { endpoint: "/p6-feed/1/annotations", md5: "old", active: true } });
  await wrapper.setProps({ endpoint: "/p6-feed/3/annotations", md5: "new" });
  finish(new Response(JSON.stringify({ post_id: 1, md5: "old", width: 100, height: 100,
    notes: [{ id: 2, post_id: 1, x: 1, y: 1, width: 10, height: 10, html: "old" }], pending: false })));
  await flushPromises();
  expect(wrapper.find(".p6-note-toggle").exists()).toBe(false);
  wrapper.unmount();
});
