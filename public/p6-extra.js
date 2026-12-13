(() => {
  "use strict";
  const feed = document.querySelector(".p6-feed");
  if (!feed) return;
  const csrf = document.querySelector('meta[name="csrf-token"]')?.content || "";
  const status = document.querySelector(".p6-status");
  const dialog = document.querySelector(".p6-comments");

  function inform(message) {
    status.textContent = message;
    setTimeout(() => { status.textContent = ""; }, 4000);
  }

  // 1) 自动播放兜底：用户第一次触摸/点击后解锁当前视频
  function unlock() {
    const video = document.querySelector(".p6-card video");
    if (!video) return;
    video.muted = true;
    video.play().catch(() => {});
  }
  document.addEventListener("pointerdown", unlock, { once: true, passive: true });

  // 2) 分享：原生分享优先，否则复制链接
  feed.addEventListener("click", async (event) => {
    const button = event.target.closest('[data-action="share"]');
    if (!button) return;
    event.preventDefault();
    const url = new URL(button.dataset.url, location.origin).href;
    try {
      if (navigator.share) {
        await navigator.share({ title: button.dataset.title || "p6+", url });
      } else if (navigator.clipboard) {
        await navigator.clipboard.writeText(url);
        inform("链接已复制");
      } else {
        window.prompt("复制链接", url);
      }
    } catch (_) { /* 用户取消分享 */ }
  });

  // 3) 左滑进作者主页，右滑返回
  let startX = 0, startY = 0, tracking = false;
  feed.addEventListener("touchstart", (event) => {
    if (event.touches.length !== 1) return;
    startX = event.touches[0].clientX;
    startY = event.touches[0].clientY;
    tracking = true;
  }, { passive: true });

  feed.addEventListener("touchend", (event) => {
    if (!tracking) return;
    tracking = false;
    const touch = event.changedTouches[0];
    const dx = touch.clientX - startX;
    const dy = touch.clientY - startY;
    if (Math.abs(dx) < 70 || Math.abs(dx) < Math.abs(dy) * 1.4) return;
    const card = document.elementFromPoint(touch.clientX, touch.clientY)?.closest(".p6-card")
      || document.querySelector(".p6-card");
    if (dx < 0) {
      const link = card?.querySelector(".p6-avatar");
      if (link) location.href = link.href;
    } else if (window.history.length > 1) {
      history.back();
    }
  }, { passive: true });

  // 4) 评论区兜底：确保点击一定打开
  feed.addEventListener("click", (event) => {
    const button = event.target.closest('[data-action="comment"]');
    if (!button || !dialog) return;
    if (dialog.open) return;
    event.preventDefault();
    dialog.showModal();
    const url = button.dataset.url;
    fetch(url, { headers: { Accept: "application/json" } })
      .then((response) => response.json())
      .then((data) => {
        const box = dialog.querySelector("[data-comments]");
        box.textContent = data.comments.length ? "" : "暂无评论";
        data.comments.forEach((entry) => {
          const item = document.createElement("article");
          const author = document.createElement("strong");
          const body = document.createElement("p");
          author.textContent = entry.author;
          body.textContent = entry.body;
          item.append(author, body);
          box.append(item);
        });
        const more = dialog.querySelector("[data-comment-more]");
        more.dataset.url = data.next || "";
        more.hidden = !data.next;
      })
      .catch(() => inform("评论加载失败"));
  }, true);
})();
