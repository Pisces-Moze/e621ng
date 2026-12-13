(() => {
  "use strict";

  const feed = document.querySelector(".p6-feed");
  if (!feed) return;

  const more = feed.querySelector(".p6-more");
  const status = document.querySelector(".p6-status");
  const dialog = document.querySelector(".p6-comments");
  const comments = dialog.querySelector("[data-comments]");
  const commentsMore = dialog.querySelector("[data-comment-more]");
  const commentForm = dialog.querySelector("form");
  const qualityDialog = document.querySelector(".p6-quality");
  const qualityList = qualityDialog.querySelector("[data-quality-list]");
  const csrf = document.querySelector('meta[name="csrf-token"]').content;
  let active, run, commentCard, notice, loading, commentRequest, qualityCard;

  function inform(message) {
    clearTimeout(notice);
    status.textContent = message;
    notice = setTimeout(() => { status.textContent = ""; }, 4000);
  }

  async function request(url, method = "GET", body, keepalive = false) {
    const response = await fetch(url, {
      method, keepalive,
      headers: { Accept: "application/json", "Content-Type": "application/json", "X-CSRF-Token": csrf },
      body: body === undefined ? undefined : JSON.stringify(body),
    });
    if (!response.ok) {
      const error = await response.json().catch(() => ({}));
      throw new Error(error.error || error.reason || "操作未完成，请重试。");
    }
    return response.status === 204 ? {} : response.json();
  }

  function stopTiming() {
    if (!run) return;
    const ended = run;
    run = null;
    const milliseconds = Math.min(Math.floor(performance.now() - ended.at), 119000);
    if (milliseconds < 250) return;
    ended.token.then(({ token }) => request(document.body.dataset.dwell, "POST", { token, milliseconds }, true)).catch(() => {});
  }

  function startTiming(card) {
    if (active !== card || run || document.hidden) return;
    const media = card.querySelector("img, video");
    if (!(media instanceof HTMLVideoElement ? media.readyState >= 2 : media.complete && media.naturalWidth)) return;
    const token = request(card.dataset.visit, "POST", { recommended: card.dataset.proof });
    token.catch(() => {});
    run = { at: performance.now(), token };
  }

  function beginPlayback(card) {
    const video = card.querySelector("video");
    if (!video) return;
    video.muted = true;
    video.defaultMuted = true;
    video.setAttribute("muted", "");
    video.playsInline = true;
    if (!video.getAttribute("src") && video.dataset.media) video.src = video.dataset.media;
    const play = () => { video.play().catch(() => {}); };
    if (video.readyState >= 2) {
      play();
    } else {
      video.addEventListener("canplay", play, { once: true });
      video.load();
    }
  }

  function activate(card) {
    if (active === card || dialog.open || qualityDialog.open) return;
    stopTiming();
    active?.querySelectorAll("video").forEach((video) => video.pause());
    active = card;
    beginPlayback(card);
    startTiming(card);
  }

  const visibility = new IntersectionObserver((entries) => {
    for (const entry of entries) {
      if (entry.isIntersecting && entry.intersectionRatio >= 0.65) activate(entry.target);
    }
  }, { root: feed, threshold: 0.65 });

  function observe(card) {
    const media = card.querySelector("img, video");
    media.addEventListener(media instanceof HTMLVideoElement ? "loadeddata" : "load", () => startTiming(card));
    visibility.observe(card);
  }

  async function loadMore() {
    if (loading || !feed.dataset.next) return;
    loading = true;
    more.disabled = true;
    try {
      const data = await request(feed.dataset.next);
      const template = document.createElement("template");
      template.innerHTML = data.html;
      const cards = [...template.content.children];
      more.before(template.content);
      for (const card of cards) observe(card);
      feed.dataset.next = data.next || "";
      more.hidden = !data.next;
    } catch (error) {
      inform(error.message);
    } finally {
      loading = false;
      more.disabled = false;
    }
  }

  async function loadComments(url, append = false) {
    const id = commentRequest = Symbol();
    if (!append) comments.textContent = "正在加载…";
    commentsMore.hidden = true;
    try {
      const data = await request(url);
      if (commentRequest !== id) return;
      if (!append) comments.textContent = data.comments.length ? "" : "暂无评论";
      for (const entry of data.comments) {
        const item = document.createElement("article");
        const author = document.createElement("strong");
        const body = document.createElement("p");
        author.textContent = entry.author;
        body.textContent = entry.body;
        item.append(author, body);
        comments.append(item);
      }
      commentsMore.dataset.url = data.next || "";
      commentsMore.hidden = !data.next;
    } catch (error) {
      if (commentRequest === id) comments.textContent = error.message;
    }
  }

  function openQuality(card) {
    const video = card.querySelector("video");
    if (!video) return;
    let sources = [];
    try { sources = JSON.parse(video.dataset.sources || "[]"); } catch (_) { sources = []; }
    if (sources.length < 2) return;
    qualityCard = card;
    qualityList.textContent = "";
    const current = Number(card.dataset.quality || 0);
    sources.forEach((source, index) => {
      const button = document.createElement("button");
      button.type = "button";
      button.textContent = source.label;
      button.setAttribute("aria-pressed", String(index === current));
      button.addEventListener("click", () => {
        const video = card.querySelector("video");
        const time = video.currentTime;
        card.dataset.quality = String(index);
        video.dataset.media = source.url;
        video.src = source.url;
        video.load();
        video.addEventListener("loadedmetadata", () => {
          video.currentTime = time;
          video.play().catch(() => {});
        }, { once: true });
        const label = card.querySelector("[data-action='quality'] b");
        if (label) label.textContent = source.label;
        qualityDialog.close();
      });
      qualityList.append(button);
    });
    qualityDialog.showModal();
  }

  feed.addEventListener("click", async (event) => {
    const button = event.target.closest("button[data-action]");
    if (!button || button.disabled) return;
    const card = button.closest(".p6-card");
    const { url, action } = button.dataset;

    if (action === "comment") {
      commentCard = card;
      stopTiming();
      active?.querySelectorAll("video").forEach((video) => video.pause());
      commentForm.querySelector("textarea").value = "";
      dialog.showModal();
      loadComments(url);
      return;
    }

    if (action === "quality") {
      active?.querySelectorAll("video").forEach((video) => video.pause());
      openQuality(card);
      return;
    }

    button.disabled = true;
    const selected = button.getAttribute("aria-pressed") === "true";
    try {
      if (action === "follow") {
        const data = await request(url, "PUT", { enabled: !selected });
        for (const control of feed.querySelectorAll("[data-author]")) {
          if (control.dataset.author !== button.dataset.author) continue;
          control.setAttribute("aria-pressed", String(data.following));
          control.textContent = data.following ? "✓" : "+";
        }
      } else {
        const data = action === "vote"
          ? await request(url, "POST", { score: 1 })
          : await request(selected ? button.dataset.remove : url, selected ? "DELETE" : "POST", selected ? undefined : { post_id: card.dataset.id });
        button.setAttribute("aria-pressed", String(action === "vote" ? data.our_score === 1 : !selected));
        button.querySelector("b").textContent = action === "vote" ? data.up : data.favorite_count;
      }
    } catch (error) {
      inform(error.message);
    } finally {
      button.disabled = false;
    }
  });

  more.addEventListener("click", loadMore);
  new IntersectionObserver(([entry]) => {
    if (entry.isIntersecting) loadMore();
  }, { root: feed, rootMargin: "260px" }).observe(more);
  for (const card of feed.querySelectorAll(".p6-card")) observe(card);

  dialog.querySelector("[data-close]").addEventListener("click", () => dialog.close());
  qualityDialog.querySelector("[data-quality-close]").addEventListener("click", () => qualityDialog.close());
  commentsMore.addEventListener("click", () => loadComments(commentsMore.dataset.url, true));
  dialog.addEventListener("close", () => {
    commentRequest = null;
    if (!active) return;
    active.querySelector("video")?.play().catch(() => {});
    startTiming(active);
  });
  qualityDialog.addEventListener("close", () => {
    if (!active) return;
    active.querySelector("video")?.play().catch(() => {});
  });
  commentForm.addEventListener("submit", async (event) => {
    event.preventDefault();
    const card = commentCard;
    const textarea = commentForm.querySelector("textarea");
    const submit = commentForm.querySelector("button");
    submit.disabled = true;
    try {
      await request(commentForm.action, "POST", { comment: { post_id: card.dataset.id, body: textarea.value } });
      if (dialog.open && commentCard === card) {
        textarea.value = "";
        loadComments(card.querySelector('[data-action="comment"]').dataset.url);
      }
    } catch (error) {
      inform(error.message);
    } finally {
      submit.disabled = false;
    }
  });
  document.addEventListener("visibilitychange", () => {
    if (document.hidden) stopTiming();
    else if (active && !dialog.open) beginPlayback(active);
  });
  window.addEventListener("pagehide", stopTiming);
})();
