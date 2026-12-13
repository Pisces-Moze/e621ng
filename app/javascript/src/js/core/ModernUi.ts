// =============================================================================
// ModernUi — 结构改版配套的前端交互模块
// -----------------------------------------------------------------------------
// 只负责「折叠 / 展开 / 手风琴 / 吸附工具栏 / 后台侧栏」这类纯增强交互，
// 不触碰任何业务逻辑、表单提交、路由、权限或鉴权。所有行为都只依赖新增的
// data-* 与 .modern-* 类，与既有脚本（Navigation / hotkeys / 投票等）完全正交。
//
// 设计原则：
//   - 无 JS 时，CSS 保证全部内容默认可见（渐进增强，内容永不丢失）。
//   - 点击触发，键盘通过原生 <button> 天然支持 Enter/Space 与焦点。
//   - 状态写入 aria-expanded，样式由 CSS 依据 aria 与 .is-collapsed 决定。
// =============================================================================

import $ from "jquery";

const NS = "data-modern-";

class ModernUi {
  private static instance: ModernUi | null = null;

  static bootstrap(): void {
    if (ModernUi.instance) return;
    ModernUi.instance = new ModernUi();
  }

  private constructor() {
    this.initAccordions();
    this.initCollapsibles();
    this.initStickyToolbar();
  }

  /* ------------------------------ Accordions ------------------------------ */
  // 结构：<section class="modern-accordion" data-modern-accordion>
  //        <h3><button class="modern-accordion-trigger" aria-expanded aria-controls>
  //        <div class="modern-accordion-body">
  // 页面默认展开，增强脚本按 data-modern-default-open 应用初始状态。
  private initAccordions(): void {
    $("[data-modern-accordion]").each((_, el) => {
      const $section = $(el);
      const $trigger = $section.find(".modern-accordion-trigger").first();
      const $body = $section.find(".modern-accordion-body").first();
      if (!$trigger.length || !$body.length) return;

      // 初始状态：优先读 data-default-open，否则读按钮上的 aria-expanded
      const defaultOpen = $section.data("modern-default-open");
      const initiallyOpen = defaultOpen !== undefined
        ? Boolean(defaultOpen)
        : $trigger.attr("aria-expanded") !== "false";

      this.applyAccordionState($trigger, $body, initiallyOpen);

      $trigger.on("click.modernui", () => {
        const open = $trigger.attr("aria-expanded") !== "true";
        this.applyAccordionState($trigger, $body, open);
      });
    });
  }

  private applyAccordionState($trigger: JQuery, $body: JQuery, open: boolean): void {
    $trigger.attr("aria-expanded", String(open));
    $body.toggleClass("is-collapsed", !open).attr("hidden", open ? null : "hidden");
  }

  /* ---------------------------- Collapsibles ------------------------------ */
  // 用于首页公告和作品列表侧栏。
  private initCollapsibles(): void {
    $(`[${NS}collapsible]`).each((_, el) => {
      const $root = $(el);
      const $toggle = $root.find("button[aria-controls]").first();
      if (!$toggle.length) return;

      const targetId = $toggle.attr("aria-controls");
      if (!targetId) return;
      const $target = $root.find("#" + targetId);
      if (!$target.length) return;

      const defaultOpen = $root.data("modern-default-open");
      const mobileCollapsed = $root.is("[data-modern-mobile-collapsed]") &&
        window.matchMedia("(max-width: 49.999rem)").matches;
      const open = defaultOpen !== undefined
        ? Boolean(defaultOpen)
        : !mobileCollapsed && $toggle.attr("aria-expanded") !== "false";

      $toggle.attr("aria-expanded", String(open));
      $target.toggleClass("is-collapsed", !open);
      $root.toggleClass("is-collapsed", !open);

      $toggle.on("click.modernui", () => {
        const nextOpen = $toggle.attr("aria-expanded") !== "true";
        $toggle.attr("aria-expanded", String(nextOpen));
        $target.toggleClass("is-collapsed", !nextOpen);
        $root.toggleClass("is-collapsed", !nextOpen);
      });
    });
  }

  /* --------------------------- Sticky toolbar ----------------------------- */
  // 给 .post-index-toolbar 增加吸顶阴影反馈；仅在滚动时添加 is-stuck 状态，
  // 方便 CSS 显示底部阴影。不改变布局本身（position: sticky 由 CSS 负责）。
  private initStickyToolbar(): void {
    const $bars = $("[data-modern-sticky]");
    if (!$bars.length) return;

    const update = (): void => {
      $bars.each((_, el) => {
        const $el = $(el);
        const rect = el.getBoundingClientRect();
        const $stickyParent = $el.closest(".post-index");
        const isStuck = $stickyParent.length
          ? rect.top <= 0
          : rect.top <= 4;
        $el.toggleClass("is-stuck", isStuck);
      });
    };

    // 仅在滚动时刷新，避免高频布局抖动
    let ticking = false;
    $(window).on("scroll.modernui resize.modernui", () => {
      if (ticking) return;
      ticking = true;
      window.requestAnimationFrame(() => {
        update();
        ticking = false;
      });
    });
    update();
  }
}

export default ModernUi;
