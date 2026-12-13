(function () {
  "use strict";

  function csrfToken() {
    var meta = document.querySelector('meta[name="csrf-token"]');
    return meta ? meta.getAttribute("content") : "";
  }

  function swapPage(url) {
    return fetch(url, {
      headers: { "X-Requested-With": "XMLHttpRequest", "Accept": "text/html" },
      credentials: "same-origin"
    }).then(function (response) {
      if (!response.ok) { window.location.assign(url); return; }
      return response.text().then(function (html) {
        var doc = new DOMParser().parseFromString(html, "text/html");
        var nextShell = doc.querySelector(".nv-shell");
        var currentShell = document.querySelector(".nv-shell");
        if (!nextShell || !currentShell) { window.location.assign(url); return; }
        currentShell.replaceWith(nextShell);
        document.title = doc.title;
        history.pushState({}, "", url);
        window.scrollTo({ top: 0 });
        document.dispatchEvent(new CustomEvent("nv:page-loaded"));
      });
    }).catch(function () { window.location.assign(url); });
  }

  document.addEventListener("submit", function (event) {
    var form = event.target;
    if (!(form instanceof HTMLFormElement)) return;

    if (form.matches("[data-nv-new]")) {
      event.preventDefault();
      fetch(form.action, {
        method: "POST",
        headers: {
          "Accept": "application/json",
          "X-CSRF-Token": csrfToken(),
          "X-Requested-With": "XMLHttpRequest"
        },
        credentials: "same-origin"
      }).then(function (response) {
        if (!response.ok) throw new Error("create failed");
        return response.json();
      }).then(function (data) {
        if (data && data.url) swapPage(data.url);
      }).catch(function () { form.submit(); });
      return;
    }

    if (form.matches("[data-nv-delete]")) {
      event.preventDefault();
      var row = form.closest(".nv-work") || form.closest(".nv-card");
      fetch(form.action, {
        method: "DELETE",
        headers: {
          "Accept": "application/json",
          "X-CSRF-Token": csrfToken(),
          "X-Requested-With": "XMLHttpRequest"
        },
        credentials: "same-origin"
      }).then(function (response) {
        if (!response.ok) throw new Error("delete failed");
        if (!row) return;
        row.style.transition = "opacity .18s ease, transform .18s ease";
        row.style.opacity = "0";
        row.style.transform = "translateY(-4px)";
        setTimeout(function () { row.remove(); }, 180);
      }).catch(function () { window.location.reload(); });
    }
  });

  window.addEventListener("popstate", function () { swapPage(window.location.href); });
})();
