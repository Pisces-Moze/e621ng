(() => {
  "use strict";
  const csrf = document.querySelector('meta[name="csrf-token"]').content;
  const status = document.querySelector(".p6-status");

  function inform(message) {
    status.textContent = message;
    setTimeout(() => { status.textContent = ""; }, 4000);
  }

  async function request(url, method, body) {
    const response = await fetch(url, {
      method,
      headers: { Accept: "application/json", "Content-Type": "application/json", "X-CSRF-Token": csrf },
      body: body === undefined ? undefined : JSON.stringify(body),
    });
    if (!response.ok) {
      const error = await response.json().catch(() => ({}));
      throw new Error(error.error || "操作未完成，请重试。");
    }
    return response.status === 204 ? {} : response.json();
  }

  async function toggle(button, on, off) {
    const selected = button.getAttribute("aria-pressed") === "true";
    button.disabled = true;
    try {
      const data = await request(selected ? off : on, selected ? "DELETE" : "POST", selected ? undefined : { post_id: button.dataset.post || document.querySelector("[data-comment-form]").dataset.post });
      return data;
    } finally {
      button.disabled = false;
    }
  }

  document.querySelectorAll("[data-detail-action]").forEach((button) => {
    button.addEventListener("click", async () => {
      const action = button.dataset.detailAction;
      const selected = button.getAttribute("aria-pressed") === "true";
      try {
        const data = action === "vote"
          ? await request(button.dataset.url, "POST", { score: 1 })
          : await request(selected ? button.dataset.remove : button.dataset.url, selected ? "DELETE" : "POST", selected ? undefined : { post_id: button.dataset.post });
        button.setAttribute("aria-pressed", String(action === "vote" ? data.our_score === 1 : !selected));
        button.querySelector("b").textContent = action === "vote" ? data.up : data.favorite_count;
      } catch (error) {
        inform(error.message);
      }
    });
  });

  const follow = document.querySelector("[data-author-follow]");
  if (follow) {
    follow.addEventListener("click", async () => {
      const selected = follow.getAttribute("aria-pressed") === "true";
      follow.disabled = true;
      try {
        const data = await request(follow.dataset.url, "PUT", { enabled: !selected });
        follow.setAttribute("aria-pressed", String(data.following));
        follow.textContent = data.following ? "已关注" : "关注";
      } catch (error) {
        inform(error.message);
      } finally {
        follow.disabled = false;
      }
    });
  }

  document.querySelectorAll("[data-comment-vote]").forEach((button) => {
    button.addEventListener("click", async () => {
      const selected = button.getAttribute("aria-pressed") === "true";
      button.disabled = true;
      try {
        const data = await request(button.dataset.url, selected ? "DELETE" : "POST", selected ? undefined : { score: 1 });
        button.setAttribute("aria-pressed", String(!selected));
        button.querySelector("b").textContent = data.score ?? button.querySelector("b").textContent;
      } catch (error) {
        inform(error.message);
      } finally {
        button.disabled = false;
      }
    });
  });

  const form = document.querySelector("[data-comment-form]");
  const textarea = form?.querySelector("textarea");
  document.querySelectorAll("[data-comment-reply]").forEach((button) => {
    button.addEventListener("click", () => {
      if (!textarea) return;
      textarea.value = `@${button.dataset.author} `;
      textarea.focus();
    });
  });
  form?.addEventListener("submit", async (event) => {
    event.preventDefault();
    const submit = form.querySelector("button");
    submit.disabled = true;
    try {
      await request(form.action, "POST", { comment: { post_id: form.dataset.post || location.pathname.split("/").pop(), body: textarea.value } });
      window.location.reload();
    } catch (error) {
      inform(error.message);
      submit.disabled = false;
    }
  });
})();
