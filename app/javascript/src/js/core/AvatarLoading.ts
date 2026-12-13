const delays = [2000, 5000, 15000, 30000, 60000];
const attempts = new WeakMap<HTMLImageElement, number>();

function retry(image: HTMLImageElement) {
  const source = image.getAttribute("src");
  if (!source) return;

  image.style.visibility = "hidden";
  const attempt = attempts.get(image) ?? 0;
  if (attempt >= delays.length) return;
  attempts.set(image, attempt + 1);

  setTimeout(() => {
    if (!image.isConnected || image.getAttribute("src") !== source) return;
    const url = new URL(source, location.href);
    url.searchParams.set("avatar_retry", String(attempt + 1));
    image.src = url.href;
  }, delays[attempt]);
}

document.addEventListener("error", (event) => {
  if (event.target instanceof HTMLImageElement && event.target.hasAttribute("data-retry-avatar")) {
    retry(event.target);
  }
}, true);

document.addEventListener("load", (event) => {
  if (event.target instanceof HTMLImageElement && event.target.hasAttribute("data-retry-avatar")) {
    event.target.style.visibility = "";
    attempts.delete(event.target);
  }
}, true);

document.addEventListener("DOMContentLoaded", () => {
  for (const image of document.querySelectorAll<HTMLImageElement>("img[data-retry-avatar]")) {
    if (image.complete && image.naturalWidth === 0 && !attempts.has(image)) retry(image);
  }
});
