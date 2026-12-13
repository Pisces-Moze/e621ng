import { afterEach, describe, expect, it, vi } from "vitest";

afterEach(() => {
  document.body.innerHTML = "";
});

async function start(): Promise<void> {
  vi.resetModules();
  const { default: ModernUi } = await import("@/core/ModernUi");
  ModernUi.bootstrap();
}

describe("ModernUi disclosures", () => {
  it("keeps the sidebar disclosure state and content visibility in sync", async () => {
    document.body.innerHTML = `
      <div data-modern-collapsible>
        <button class="sidebar-collapse-toggle" aria-controls="post-index-sidebar-body" aria-expanded="true">Filters</button>
        <div id="post-index-sidebar-body"><a href="/tags">Tags</a></div>
      </div>`;
    await start();

    const button = document.querySelector("button");
    const panel = document.getElementById("post-index-sidebar-body");
    button.click();
    expect(button.getAttribute("aria-expanded")).toBe("false");
    expect(panel.classList.contains("is-collapsed")).toBe(true);
    button.click();
    expect(button.getAttribute("aria-expanded")).toBe("true");
    expect(panel.classList.contains("is-collapsed")).toBe(false);
  });

  it("opens initially collapsed detail panels without replacing their content", async () => {
    document.body.innerHTML = `
      <section data-modern-accordion data-modern-default-open="false">
        <h3><button class="modern-accordion-trigger" aria-controls="post-history-body" aria-expanded="true">History</button></h3>
        <div class="modern-accordion-body" id="post-history-body"><a href="/post_versions">Edits</a></div>
      </section>`;
    await start();

    const button = document.querySelector("button");
    const panel = document.getElementById("post-history-body");
    expect(button.getAttribute("aria-expanded")).toBe("false");
    expect(panel.hidden).toBe(true);
    button.click();
    expect(button.getAttribute("aria-expanded")).toBe("true");
    expect(panel.hidden).toBe(false);
    expect(panel.querySelector("a")?.getAttribute("href")).toBe("/post_versions");
  });
});
