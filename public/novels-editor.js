(function () {
  "use strict";

  var MAX_BYTES = 3 * 1024 * 1024;
  var TYPES = ["image/jpeg", "image/png", "image/webp"];
  var MIN_W = 600, MIN_H = 800, MAX_W = 3000, MAX_H = 4000;
  var RATIO = 0.75, TOLERANCE = 0.02;
  var VW = 300, VH = 400;
  var TAG_CATEGORY_LABELS = {
    general: "通用", genre: "题材", artist: "创作者", copyright: "系列",
    character: "角色", species: "物种", lore: "设定", meta: "其他",
  };

  function setHint(root, text, kind) {
    var hint = root.querySelector("[data-cover-hint]");
    if (!hint) return;
    hint.textContent = text;
    hint.dataset.kind = kind || "";
  }

  function showPreview(root, blob) {
    var preview = root.querySelector("[data-cover-preview]");
    if (!preview) return;
    preview.innerHTML = "";
    var img = document.createElement("img");
    img.alt = "封面预览";
    var url = URL.createObjectURL(blob);
    img.onload = img.onerror = function () { URL.revokeObjectURL(url); };
    img.src = url;
    preview.appendChild(img);
  }

  function assignFile(input, blob, name) {
    try {
      var file = new File([blob], name || "cover.jpg", { type: "image/jpeg" });
      var dt = new DataTransfer();
      dt.items.add(file);
      input.files = dt.files;
      return true;
    } catch (error) {
      return false;
    }
  }

  function closeOverlay(overlay) {
    if (overlay && overlay.parentNode) overlay.parentNode.removeChild(overlay);
  }

  function openCropper(root, input, image, onCancel, onReady) {
    var overlay = document.createElement("div");
    overlay.className = "nv-crop-overlay";
    overlay.innerHTML =
      '<div class="nv-crop-dialog" role="dialog" aria-modal="true" aria-label="裁切封面">' +
        '<header><h2>裁切封面</h2><p>拖动图片，调整到 3 : 4 的框内</p></header>' +
        '<div class="nv-crop-stage"><canvas width="' + VW + '" height="' + VH + '"></canvas></div>' +
        '<label class="nv-crop-zoom">缩放' +
          '<input type="range" min="1" max="3" step="0.05" value="1" data-crop-zoom>' +
        '</label>' +
        '<footer>' +
          '<button type="button" class="nv-btn nv-btn--ghost" data-crop-cancel>取消</button>' +
          '<button type="button" class="nv-btn nv-btn--primary" data-crop-confirm>使用这张</button>' +
        '</footer>' +
      '</div>';
    document.body.appendChild(overlay);

    var canvas = overlay.querySelector("canvas");
    var ctx = canvas.getContext("2d");
    var zoomInput = overlay.querySelector("[data-crop-zoom]");
    var base = Math.max(VW / image.width, VH / image.height);
    var zoom = 1;
    var offsetX = (VW - image.width * base) / 2;
    var offsetY = (VH - image.height * base) / 2;

    function clamp() {
      var w = image.width * base * zoom;
      var h = image.height * base * zoom;
      offsetX = Math.min(0, Math.max(VW - w, offsetX));
      offsetY = Math.min(0, Math.max(VH - h, offsetY));
    }

    function paint() {
      clamp();
      ctx.clearRect(0, 0, VW, VH);
      ctx.fillStyle = "#000";
      ctx.fillRect(0, 0, VW, VH);
      ctx.drawImage(image, offsetX, offsetY, image.width * base * zoom, image.height * base * zoom);
    }

    function recenter(previousZoom) {
      var cx = (VW / 2 - offsetX) / previousZoom;
      var cy = (VH / 2 - offsetY) / previousZoom;
      offsetX = VW / 2 - cx * zoom;
      offsetY = VH / 2 - cy * zoom;
    }

    zoomInput.addEventListener("input", function () {
      var next = parseFloat(zoomInput.value) || 1;
      recenter(zoom);
      zoom = next;
      paint();
    });

    var dragging = false, lastX = 0, lastY = 0;
    canvas.addEventListener("pointerdown", function (event) {
      dragging = true;
      lastX = event.clientX;
      lastY = event.clientY;
      canvas.setPointerCapture(event.pointerId);
    });
    canvas.addEventListener("pointermove", function (event) {
      if (!dragging) return;
      offsetX += event.clientX - lastX;
      offsetY += event.clientY - lastY;
      lastX = event.clientX;
      lastY = event.clientY;
      paint();
    });
    canvas.addEventListener("pointerup", function () { dragging = false; });
    canvas.addEventListener("pointercancel", function () { dragging = false; });

    overlay.querySelector("[data-crop-cancel]").addEventListener("click", function () {
      input.value = "";
      onCancel();
      setHint(root, "已取消裁切，请重新选择图片。", "");
      closeOverlay(overlay);
    });

    overlay.querySelector("[data-crop-confirm]").addEventListener("click", function () {
      var out = document.createElement("canvas");
      out.width = 900;
      out.height = 1200;
      var octx = out.getContext("2d");
      var factor = 900 / VW;
      octx.fillStyle = "#000";
      octx.fillRect(0, 0, out.width, out.height);
      octx.drawImage(image, offsetX * factor, offsetY * factor,
                     image.width * base * zoom * factor, image.height * base * zoom * factor);
      out.toBlob(function (blob) {
        if (!overlay.isConnected) return;
        if (!blob || blob.size > MAX_BYTES) { setHint(root, "裁切失败或结果超过 3 MB，请重试。", "err"); return; }
        if (!assignFile(input, blob, "cover.jpg")) {
          setHint(root, "当前浏览器不支持裁切结果回填，请换用现代浏览器。", "err");
          return;
        }
        onReady(blob);
        setHint(root, "已裁切为 900×1200，保存或送审时上传。", "ok");
        closeOverlay(overlay);
      }, "image/jpeg", 0.92);
    });

    paint();
  }

  function setup(root) {
    var input = root.querySelector("[data-cover-input]");
    var pick = root.querySelector("[data-cover-pick]");
    var clear = root.querySelector("[data-cover-clear]");
    if (!input || !pick) return;
    var remove = root.querySelector("[data-cover-remove]");
    var preview = root.querySelector("[data-cover-preview]");
    var initialPreview = preview.innerHTML;
    var emptyPreview = '<span class="nv-cover-empty">3 : 4</span>';
    var checking = false;
    var selection = 0;

    function restorePreview() {
      checking = false;
      preview.innerHTML = remove.value === "1" ? emptyPreview : initialPreview;
    }

    function ready(blob) {
      checking = false;
      remove.value = "0";
      showPreview(root, blob);
      root.dispatchEvent(new CustomEvent("novels:cover-dirty", { bubbles: true, detail: { mode: "upload" } }));
    }

    input.form.addEventListener("submit", function (event) {
      if (!checking) return;
      event.preventDefault();
      event.stopImmediatePropagation();
      setHint(root, "请先完成封面检查或裁切。", "err");
    }, true);

    pick.addEventListener("click", function () { input.click(); });

    if (clear) {
      clear.addEventListener("click", function () {
        input.value = "";
        selection++;
        remove.value = "1";
        restorePreview();
        remove.dispatchEvent(new Event("input", { bubbles: true }));
        setHint(root, "保存草稿后移除封面，已发布封面会在审核通过后更新。", "");
      });
    }

    input.addEventListener("change", function () {
      var file = input.files && input.files[0];
      if (!file) return;
      var currentSelection = ++selection;
      checking = true;
      if (TYPES.indexOf(file.type) < 0) {
        setHint(root, "只支持 JPG / PNG / WebP。", "err");
        input.value = "";
        restorePreview();
        return;
      }
      if (file.size > 15 * 1024 * 1024) {
        setHint(root, "待裁切图片不能超过 15 MB。", "err");
        input.value = "";
        restorePreview();
        return;
      }
      var url = URL.createObjectURL(file);
      var image = new Image();
      image.onload = function () {
        URL.revokeObjectURL(url);
        if (currentSelection !== selection) return;
        if (image.width < MIN_W || image.height < MIN_H) {
          input.value = "";
          restorePreview();
          setHint(root, "原图至少需要 600×800。", "err");
          return;
        }
        var ratioOk = Math.abs(image.width / image.height - RATIO) <= TOLERANCE;
        var sizeOk = image.width >= MIN_W && image.height >= MIN_H && image.width <= MAX_W && image.height <= MAX_H;
        if (ratioOk && sizeOk && file.size <= MAX_BYTES) {
          ready(file);
          setHint(root, "已就绪：" + image.width + "×" + image.height + "，" + Math.round(file.size / 1024) + " KB。", "ok");
        } else {
          openCropper(root, input, image, restorePreview, ready);
        }
      };
      image.onerror = function () {
        URL.revokeObjectURL(url);
        if (currentSelection !== selection) return;
        setHint(root, "无法读取这张图片。", "err");
        input.value = "";
        restorePreview();
      };
      image.src = url;
    });
  }

  function setupTagField(field, endpoint) {
    if (field.dataset.tagReady === "1") return;
    field.dataset.tagReady = "1";

    var hidden = field.querySelector("[data-tag-value]");
    var chips = field.querySelector("[data-tag-chips]");
    var input = field.querySelector("[data-tag-input]");
    var suggest = field.querySelector("[data-tag-suggest]");
    var max = parseInt(field.getAttribute("data-max"), 10) || 12;
    var category = field.getAttribute("data-category") || "general";
    var items = (hidden.value || "").trim().split(/[\s,，]+/u).filter(Boolean);
    var timer = 0;

    function normalize(value) {
      return String(value || "").trim().replace(/\s+/gu, "_");
    }

    function valid(name) {
      return !!name && name.length <= 160 && name.charAt(0) !== "-" && !/[:!~*?{},]/u.test(name);
    }

    function exists(name) {
      var key = name.toLowerCase();
      return items.some(function (item) { return item.toLowerCase() === key; });
    }

    function sync() {
      hidden.value = items.join(" ");
      hidden.dispatchEvent(new Event("input", { bubbles: true }));
    }

    function closeSuggest() {
      suggest.hidden = true;
      suggest.replaceChildren();
    }

    function renderChips() {
      chips.replaceChildren();
      items.forEach(function (name) {
        var chip = document.createElement("span");
        chip.className = "nv-tag-chip nv-tagcat--" + category;
        var label = document.createElement("span");
        label.textContent = name;
        var remove = document.createElement("button");
        remove.type = "button";
        remove.className = "nv-tag-remove";
        remove.setAttribute("aria-label", "删除 " + name);
        remove.textContent = "×";
        remove.addEventListener("click", function () {
          items = items.filter(function (item) { return item !== name; });
          renderChips();
          sync();
          input.focus();
        });
        chip.appendChild(label);
        chip.appendChild(remove);
        chips.appendChild(chip);
      });
      input.placeholder = items.length >= max ? "每组最多 " + max + " 个" : "输入词条后按回车";
    }

    function add(name) {
      name = normalize(name);
      if (!valid(name) || items.length >= max || exists(name)) return false;
      items.push(name);
      renderChips();
      sync();
      return true;
    }

    function choose(value) {
      var name = typeof value === "string" ? value : value.name;
      if (!add(name)) return false;
      input.value = "";
      closeSuggest();
      input.focus();
      return true;
    }

    function renderSuggestions(tags) {
      suggest.replaceChildren();
      if (!tags.length) { suggest.hidden = true; return; }
      tags.forEach(function (tag) {
        var button = document.createElement("button");
        button.type = "button";
        button.className = "nv-tag-suggest-item nv-tagcat--" + (tag.category || category);
        var dot = document.createElement("span");
        dot.className = "nv-tag-suggest-dot";
        var label = document.createElement("span");
        label.className = "nv-tag-suggest-name";
        label.textContent = tag.name;
        var kind = document.createElement("span");
        kind.className = "nv-tag-suggest-cat";
        kind.textContent = TAG_CATEGORY_LABELS[tag.category] || tag.category || category;
        button.appendChild(dot);
        button.appendChild(label);
        button.appendChild(kind);
        button.addEventListener("mousedown", function (event) { event.preventDefault(); });
        button.addEventListener("click", function () { choose(tag); });
        suggest.appendChild(button);
      });
      suggest.hidden = false;
    }

    function lookup(query) {
      if (!endpoint) return;
      // 同源相对路径，严格编码；避免 host 丢失或冒号/引号被原样拼进 query。
      var base = new URL(endpoint || "/novel_tags.json", window.location.origin);
      var url = base.pathname + "?category=" + encodeURIComponent(category) +
        "&q=" + encodeURIComponent(query);
      fetch(url, { headers: { Accept: "application/json" } })
        .then(function (response) { return response.ok ? response.json() : []; })
        .then(function (tags) {
          if (input.value.trim() !== query || document.activeElement !== input) return;
          renderSuggestions(tags.filter(function (tag) { return !exists(tag.name); }).slice(0, 8));
        })
        .catch(function () { /* 手动输入仍可用 */ });
    }

    input.addEventListener("input", function () {
      window.clearTimeout(timer);
      var query = input.value.trim();
      if (!query) { closeSuggest(); return; }
      timer = window.setTimeout(function () { lookup(query); }, 220);
    });

    input.addEventListener("keydown", function (event) {
      if (event.isComposing) return;
      if (event.key === "Enter") {
        event.preventDefault();
        choose(input.value);
        return;
      }
      if (event.key === "Escape") { closeSuggest(); return; }
      if (event.key === "ArrowDown" && !suggest.hidden) {
        var first = suggest.querySelector("button");
        if (first) { event.preventDefault(); first.focus(); }
      }
    });

    input.addEventListener("blur", function () { window.setTimeout(closeSuggest, 150); });
    document.addEventListener("novels:tags-restore", function () {
      items = (hidden.value || "").trim().split(/[\s,，]+/u).filter(Boolean);
      renderChips();
    });
    renderChips();
  }

  function setupTags() {
    var studio = document.querySelector("[data-novel-studio]");
    var endpoint = studio && studio.getAttribute("data-tag-url");
    document.querySelectorAll("[data-tag-field]").forEach(function (field) {
      setupTagField(field, endpoint);
    });
  }

  function boot() {
    document.querySelectorAll("[data-cover-uploader]").forEach(setup);
    setupTags();
  }

  if (document.readyState === "loading") document.addEventListener("DOMContentLoaded", boot);
  else boot();
  document.addEventListener("nv:page-loaded", boot);
})();
