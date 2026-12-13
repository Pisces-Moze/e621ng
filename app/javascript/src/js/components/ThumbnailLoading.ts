const IMAGE = "article.thumbnail a.thm-link picture img";
const RETRY_DELAYS = [1_500, 8_000, 65_000];

type RetryState = {
  original: string;
  attempts: number;
  pending?: boolean;
  timer?: number;
  shortRetryQueued?: boolean;
  shortRetryUsed?: boolean;
  button?: HTMLButtonElement;
};

export default function startThumbnailLoading (): void {
  const retries = new WeakMap<HTMLImageElement, RetryState>();
  const observer = typeof IntersectionObserver === "undefined" ? undefined :
    new IntersectionObserver(entries => {
      for (const { target, isIntersecting } of entries)
        if (isIntersecting && target instanceof HTMLImageElement) {
          prioritize(target);
          const state = retries.get(target);
          if (state) schedule(target, state);
        }
    });
  const focusObserver = typeof IntersectionObserver === "undefined" ? undefined :
    new IntersectionObserver(entries => {
      for (const { target, isIntersecting } of entries) {
        if (!isIntersecting || !(target instanceof HTMLImageElement)) continue;
        const state = retries.get(target);
        if (state) schedule(target, state);
      }
    }, { rootMargin: `-${Math.round(window.innerHeight * .3)}px 0px` });

  function visible (image: HTMLImageElement): boolean {
    const bounds = image.getBoundingClientRect();
    return image.isConnected && !document.hidden && !image.closest(".blacklisted") &&
      bounds.bottom > 0 && bounds.top < window.innerHeight && bounds.right > 0 && bounds.left < window.innerWidth;
  }

  function prioritize (image: HTMLImageElement): void {
    if (image.closest(".blacklisted") || document.hidden) return;
    image.fetchPriority = "high";
    image.loading = "eager";
    observer?.unobserve(image);
  }

  function isFocused (image: HTMLImageElement): boolean {
    const link = image.closest("a.thm-link");
    if (link?.matches(":focus-within, :hover")) return true;

    const bounds = image.getBoundingClientRect();
    return bounds.bottom > window.innerHeight * .3 && bounds.top < window.innerHeight * .7;
  }

  function retry (image: HTMLImageElement, state: RetryState): void {
    if (!image.isConnected || image.closest(".blacklisted")) return;
    state.attempts++;
    state.pending = true;
    image.closest("picture")?.querySelectorAll("source").forEach(source => source.remove());
    const url = new URL(state.original, document.baseURI);
    url.searchParams.set("_thumb_retry", String(Date.now()));
    image.src = url.href;
  }

  function schedule (image: HTMLImageElement, state: RetryState): void {
    if (state.button || state.pending) return;
    if (state.attempts >= RETRY_DELAYS.length) {
      focusObserver?.unobserve(image);
      const button = document.createElement("button");
      button.className = "st-button thumbnail-retry";
      button.type = "button";
      button.textContent = "重试缩略图";
      image.closest("a.thm-link")?.after(button);
      state.button = button;
      button.addEventListener("click", () => {
        button.remove();
        state.button = undefined;
        state.attempts = 0;
        state.shortRetryUsed = false;
        focusObserver?.observe(image);
        retry(image, state);
      });
      return;
    }
    if (!visible(image)) {
      observer?.observe(image);
      return;
    }
    const shortRetry = !state.shortRetryUsed && isFocused(image);
    if (state.timer !== undefined) {
      if (!shortRetry || state.shortRetryQueued) return;
      window.clearTimeout(state.timer);
    }
    state.shortRetryQueued = shortRetry;
    state.timer = window.setTimeout(() => {
      state.timer = undefined;
      state.shortRetryQueued = false;
      if (visible(image) && navigator.onLine) {
        if (shortRetry && !isFocused(image)) {
          schedule(image, state);
          return;
        }
        if (shortRetry) state.shortRetryUsed = true;
        retry(image, state);
      }
      else if (!visible(image)) observer?.observe(image);
    }, shortRetry ? 400 : RETRY_DELAYS[state.attempts] + Math.random() * 500);
  }

  function failed (image: HTMLImageElement): void {
    const original = image.getAttribute("src");
    if (!original) return;
    let state = retries.get(image);
    if (!state) {
      state = { original, attempts: 0 };
      retries.set(image, state);
      image.dataset.thumbnailFailed = "";
      focusObserver?.observe(image);
    }
    state.pending = false;
    schedule(image, state);
  }

  document.addEventListener("error", ({ target }) => {
    if (target instanceof HTMLImageElement && target.matches(IMAGE)) failed(target);
  }, true);
  document.addEventListener("load", ({ target }) => {
    if (!(target instanceof HTMLImageElement)) return;
    const state = retries.get(target);
    if (!state) return;
    window.clearTimeout(state.timer);
    state.button?.remove();
    retries.delete(target);
    delete target.dataset.thumbnailFailed;
    observer?.unobserve(target);
    focusObserver?.unobserve(target);
  }, true);

  const resume = () => document.querySelectorAll<HTMLImageElement>("img[data-thumbnail-failed]").forEach(image => {
    const state = retries.get(image);
    if (state) schedule(image, state);
  });
  window.addEventListener("online", resume);
  document.addEventListener("visibilitychange", () => { if (!document.hidden) resume(); });
  for (const event of ["focusin", "pointerover"]) {
    document.addEventListener(event, ({ target }) => {
      if (!(target instanceof Element)) return;
      const image = target.closest("article.thumbnail a.thm-link")?.querySelector<HTMLImageElement>("picture img");
      if (image) {
        prioritize(image);
        const state = retries.get(image);
        if (state) schedule(image, state);
      }
    });
  }

  document.querySelectorAll<HTMLImageElement>(IMAGE).forEach(image => {
    if (image.complete && !image.naturalWidth && image.currentSrc) failed(image);
    else if (!image.complete && image.closest(".posts-container")) observer?.observe(image);
  });
}
