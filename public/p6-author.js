(() => {
  "use strict";
  const button = document.querySelector("[data-author-follow]");
  if (!button) return;
  const status = document.querySelector(".p6-status");
  const csrf = document.querySelector('meta[name="csrf-token"]')?.content || "";

  button.addEventListener("click", async () => {
    const selected = button.getAttribute("aria-pressed") === "true";
    button.disabled = true;
    try {
      const response = await fetch(button.dataset.url, {
        method: "PUT",
        headers: { Accept: "application/json", "Content-Type": "application/json", "X-CSRF-Token": csrf },
        body: JSON.stringify({ enabled: !selected }),
      });
      if (!response.ok) {
        const error = await response.json().catch(() => ({}));
        throw new Error(error.error || "操作未完成，请重试。");
      }
      const data = await response.json();
      button.setAttribute("aria-pressed", String(data.following));
      button.textContent = data.following ? "已关注" : "关注";
    } catch (error) {
      if (status) {
        status.textContent = error.message;
        setTimeout(() => { status.textContent = ""; }, 4000);
      }
    } finally {
      button.disabled = false;
    }
  });
})();
