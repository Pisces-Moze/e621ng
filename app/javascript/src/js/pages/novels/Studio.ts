import { Editor } from "@tiptap/core";
import StarterKit from "@tiptap/starter-kit";
import Image from "@tiptap/extension-image";
import TurndownService from "turndown";
import { marked } from "marked";

interface Chapter {
  id: string;
  title: string;
  markdown?: string;
  html?: string;
}

interface SaveResponse {
  version?: number;
  error?: string;
  conflict?: boolean;
  current_version?: number;
  server?: Record<string, string>;
}

interface ConflictState {
  base: Record<string, string>;
  server: Record<string, string>;
  version: number;
}

interface PreviewResponse {
  synopsis_html?: string;
  chapters?: Array<{ id: string; title: string; html: string }>;
  error?: string;
}

type FormField = HTMLInputElement | HTMLTextAreaElement | HTMLSelectElement;

interface LocalDraft {
  v: number;
  savedAt: number;
  baseLockVersion: string;
  coverPending: boolean;
  needsResolution?: boolean;
  coverMode: "upload" | "remove" | null;
  payload: Record<string, string>;
}

const LOCAL_SCHEMA = 1;
const RETRY_DELAYS = [1000, 2000, 4000];

const turndown = new TurndownService({
  headingStyle: "atx",
  hr: "---",
  bulletListMarker: "-",
  codeBlockStyle: "fenced",
  emDelimiter: "*",
  strongDelimiter: "**",
  linkStyle: "inlined",
});
turndown.addRule("strikethrough", {
  filter: (node) => ["S", "DEL", "STRIKE"].includes(node.nodeName),
  replacement: (content) => `~~${content}~~`,
});

turndown.keep("u");

const commands: Record<string, (editor: Editor) => boolean> = {
  bold: editor => editor.chain().focus().toggleBold().run(),
  italic: editor => editor.chain().focus().toggleItalic().run(),
  underline: editor => editor.chain().focus().toggleUnderline().run(),
  strike: editor => editor.chain().focus().toggleStrike().run(),
  paragraph: editor => editor.chain().focus().setParagraph().run(),
  heading: editor => editor.chain().focus().toggleHeading({ level: 2 }).run(),
  quote: editor => editor.chain().focus().toggleBlockquote().run(),
  bullets: editor => editor.chain().focus().toggleBulletList().run(),
  ordered: editor => editor.chain().focus().toggleOrderedList().run(),
  code: editor => editor.chain().focus().toggleCode().run(),
  codeBlock: editor => editor.chain().focus().toggleCodeBlock().run(),
  link: editor => {
    const previous = editor.getAttributes("link").href as string | undefined;
    const href = window.prompt("链接地址", previous ?? "https://");
    if (href === null) return false;
    if (!href.trim()) return editor.chain().focus().unsetLink().run();
    return editor.chain().focus().extendMarkRange("link").setLink({ href: href.trim() }).run();
  },
  divider: editor => editor.chain().focus().setHorizontalRule().run(),
  undo: editor => editor.chain().focus().undo().run(),
  redo: editor => editor.chain().focus().redo().run(),
};

const toggleFormats: Record<string, string> = {
  bold: "bold", italic: "italic", underline: "underline", strike: "strike",
  paragraph: "paragraph", heading: "heading", quote: "blockquote", bullets: "bulletList", ordered: "orderedList",
  code: "code", codeBlock: "codeBlock", link: "link",
};

function wordCount (html: string): number {
  const blocks = html.replace(/<\/(p|h2|h3|li)>|<br\s*\/?>/gi, " ");
  const text = new DOMParser().parseFromString(blocks, "text/html").body.textContent ?? "";
  const han = text.match(/\p{Script=Han}/gu)?.length ?? 0;
  const words = text.replace(/\p{Script=Han}/gu, " ").match(/[\p{L}\p{N}]+/gu)?.length ?? 0;
  return han + words;
}

function chapterId (): string {
  return Array.from(crypto.getRandomValues(new Uint8Array(16)), value => value.toString(16).padStart(2, "0")).join("");
}

export default function start (form: HTMLFormElement): void {
  const studio = form.querySelector<HTMLElement>("[data-novel-studio]")!;
  const chapterList = studio.querySelector<HTMLOListElement>("[data-chapter-list]")!;
  const chapterTitle = studio.querySelector<HTMLInputElement>("#novel-chapter-title")!;
  const editorMount = studio.querySelector<HTMLElement>("[data-rich-editor]")!;
  const markdownInput = studio.querySelector<HTMLTextAreaElement>("[data-markdown-editor]")!;
  const modeButtons = Array.from(studio.querySelectorAll<HTMLButtonElement>("[data-editor-mode]"));
  const previewButton = studio.querySelector<HTMLButtonElement>("[data-novel-preview]")!;
  const previewModal = document.querySelector<HTMLElement>("[data-preview-modal]")!;
  const previewTabs = document.querySelector<HTMLElement>("[data-preview-tabs]")!;
  const previewBody = document.querySelector<HTMLElement>("[data-preview-body]")!;
  const toolbarGroup = studio.querySelector<HTMLElement>(".novel-studio-toolbar");
  const authorUrl = form.elements.namedItem("novel[author_url]") as HTMLInputElement | null;
  const authorUrlError = form.querySelector<HTMLElement>("[data-author-url-error]");
  const version = form.elements.namedItem("novel[lock_version]") as HTMLInputElement;
  const source = form.elements.namedItem("novel[chapters_json]") as HTMLInputElement;
  const cover = form.elements.namedItem("novel[cover]") as HTMLInputElement;
  const status = document.getElementById("novel-save-status")!;
  const totalCount = document.getElementById("novel-word-count") as HTMLOutputElement;
  const chapterCount = document.getElementById("novel-chapter-count") as HTMLOutputElement;
  const formError = document.getElementById("novel-form-error");
  const conflictPanel = document.getElementById("novel-conflict");
  const conflictMessage = document.getElementById("novel-conflict-message");
  const coverField = form.querySelector<HTMLElement>(".nv-cover-field");
  const coverError = form.querySelector<HTMLElement>("[data-cover-error]");
  const actionButtons = Array.from(studio.querySelectorAll<HTMLButtonElement>("[data-chapter-action]"));
  const toolbar = Array.from(studio.querySelectorAll<HTMLButtonElement>("[data-editor-command]"));
  const fields = new Map(Array.from(form.querySelectorAll<FormField>("[data-autosave]"), field => [field.name.slice(6, -1), field]));
  let basePayload: Record<string, string> = Object.fromEntries(Array.from(fields, ([key, field]) => [key, fieldValue(field)]));
  const endpoint = new URL(form.action);
  endpoint.pathname += ".json";
  const beaconEndpoint = new URL(form.action);
  beaconEndpoint.pathname += "/autosave_beacon";
  const previewEndpoint = new URL(form.action);
  previewEndpoint.pathname += "/preview";
  const token = document.querySelector<HTMLMetaElement>('meta[name="csrf-token"]')!.content;
  const authenticity = (form.elements.namedItem("authenticity_token") as HTMLInputElement | null)?.value ?? token;
  const novelId = form.dataset.novelId ?? "";
  const userId = form.dataset.userId ?? "";
  const storageKey = novelId && userId ? `novels:draft:${novelId}:${userId}` : "";
  const modeKey = userId ? `novels:editor-mode:${userId}` : "novels:editor-mode";
  let mode: "visual" | "markdown" = localStorage.getItem(modeKey) === "markdown" ? "markdown" : "visual";
  let syncing = false;
  let selected = 0;
  let editor: Editor | undefined;
  let chapters: Chapter[] = [];
  let counts = new Map<string, number>();
  let dirty = false;
  let submitting = false;
  let timer: number | undefined;
  let retryTimer: number | undefined;
  let retryCount = 0;
  let saving: Promise<void> | undefined;
  let abortController: AbortController | undefined;
  let lastSaveRetryable = false;
  let localRevision = 0;
  let coverDirty = false;
  let removeDirty = false;
  let restoredLocal = false;
  let lastBeaconAt = 0;
  let conflict: ConflictState | null = null;

  function normalizeChapters (value: Array<Partial<Chapter>>): Chapter[] {
    return value.map((chapter) => ({
      id: String(chapter.id ?? ""),
      title: String(chapter.title ?? ""),
      markdown: typeof chapter.markdown === "string"
        ? chapter.markdown
        : turndown.turndown(String(chapter.html ?? "")),
    })).filter((chapter) => chapter.id);
  }

  function serializeChapters (): string {
    return JSON.stringify(chapters.map((chapter) => ({
      id: chapter.id,
      title: chapter.title,
      markdown: chapter.markdown ?? "",
    })));
  }

  type MarkdownEdit = { value: string; start: number; end: number };
  const undoEdits: MarkdownEdit[] = [];
  const redoEdits: MarkdownEdit[] = [];
  let beforeMarkdownEdit: MarkdownEdit | undefined;
  let restoringMarkdownEdit = false;

  function markdownEdit (): MarkdownEdit {
    return { value: markdownInput.value, start: markdownInput.selectionStart, end: markdownInput.selectionEnd };
  }

  function resetMarkdownHistory (): void {
    undoEdits.length = 0;
    redoEdits.length = 0;
    beforeMarkdownEdit = undefined;
  }

  function moveMarkdownHistory (from: MarkdownEdit[], to: MarkdownEdit[]): void {
    const edit = from.pop();
    if (!edit) return;
    to.push(markdownEdit());
    restoringMarkdownEdit = true;
    markdownInput.value = edit.value;
    markdownInput.setSelectionRange(edit.start, edit.end);
    markdownInput.dispatchEvent(new Event("input", { bubbles: true }));
    restoringMarkdownEdit = false;
  }

  function renderModeView (): void {
    const markdown = mode === "markdown";
    markdownInput.hidden = !markdown;
    editorMount.hidden = markdown;
    if (toolbarGroup) toolbarGroup.hidden = false;
    for (const button of modeButtons) {
      button.setAttribute("aria-pressed", String(button.dataset.editorMode === mode));
    }
    if (markdown) {
      const value = chapters[selected]?.markdown ?? "";
      if (markdownInput.value !== value) {
        resetMarkdownHistory();
        markdownInput.value = value;
      }
    }
  }

  function replaceMarkdownSelection (start: number, end: number, text: string, selectionStart: number, selectionEnd: number): void {
    beforeMarkdownEdit = markdownEdit();
    markdownInput.setRangeText(text, start, end, "select");
    markdownInput.focus();
    markdownInput.setSelectionRange(selectionStart, selectionEnd);
    markdownInput.dispatchEvent(new Event("input", { bubbles: true }));
  }

  function selectedLineRange (): { start: number; end: number; collapsed: boolean } {
    const value = markdownInput.value;
    const start = markdownInput.selectionStart;
    const end = markdownInput.selectionEnd;
    const lineStart = start === 0 ? 0 : value.lastIndexOf("\n", start - 1) + 1;
    const lastSelected = end > start && value[end - 1] === "\n" ? end - 1 : end;
    let lineEnd = value.indexOf("\n", lastSelected);
    if (lineEnd === -1) lineEnd = value.length;
    return { start: lineStart, end: lineEnd, collapsed: start === end };
  }

  function applyLinePrefix (prefix: (index: number) => string): void {
    const range = selectedLineRange();
    const original = markdownInput.value.slice(range.start, range.end);
    const lines = original.split("\n");
    const replacement = lines.map((line, index) => `${prefix(index)}${line}`).join("\n");
    const selectionStart = range.collapsed
      ? range.start + prefix(0).length
      : range.start;
    const selectionEnd = range.collapsed
      ? selectionStart
      : range.start + replacement.length;
    replaceMarkdownSelection(range.start, range.end, replacement, selectionStart, selectionEnd);
  }

  function applyWrap (prefix: string, suffix: string, placeholder = ""): void {
    const start = markdownInput.selectionStart;
    const end = markdownInput.selectionEnd;
    if (start === end) {
      const text = `${prefix}${suffix}`;
      replaceMarkdownSelection(start, end, text, start + prefix.length, start + prefix.length);
      return;
    }
    const selected = markdownInput.value.slice(start, end);
    const text = `${prefix}${selected}${suffix}`;
    replaceMarkdownSelection(start, end, text, start, start + text.length);
  }

  function applyPlainParagraph (): void {
    const { start, end, collapsed } = selectedLineRange();
    const html = document.createElement("template");
    const plain = markdownInput.value.slice(start, end).split("\n").map(line => {
      const unprefixed = line.replace(/^(?: {0,3}(?:#{1,6}(?:[ \t]+|$)|>[ \t]?|(?:[-+*]|\d{1,9}[.)])[ \t]+))+/, "");
      html.innerHTML = String(marked.parseInline(unprefixed));
      for (const image of html.content.querySelectorAll("img")) image.replaceWith(image.alt);
      return html.content.textContent ?? "";
    }).join("\n");
    replaceMarkdownSelection(start, end, plain, collapsed ? start + plain.length : start, start + plain.length);
  }

  function applyMarkdownCommand (command: string): void {
    if (!markdownInput) return;
    markdownInput.focus();
    switch (command) {
      case "bold":
        applyWrap("**", "**", "粗体");
        break;
      case "italic":
        applyWrap("*", "*", "斜体");
        break;
      case "heading":
        applyLinePrefix(() => "## ");
        break;
      case "bullets":
        applyLinePrefix(() => "- ");
        break;
      case "ordered":
        applyLinePrefix((index) => `${index + 1}. `);
        break;
      case "quote":
        applyLinePrefix(() => "> ");
        break;
      case "code":
        applyWrap("`", "`", "code");
        break;
      case "codeBlock": {
        const start = markdownInput.selectionStart;
        const end = markdownInput.selectionEnd;
        if (start === end) {
          const text = "```\n\n```";
          replaceMarkdownSelection(start, end, text, start + 4, start + 4);
        } else {
          const selected = markdownInput.value.slice(start, end);
          const text = `\`\`\`\n${selected}\n\`\`\``;
          replaceMarkdownSelection(start, end, text, start, start + text.length);
        }
        break;
      }
      case "link": {
        const start = markdownInput.selectionStart;
        const end = markdownInput.selectionEnd;
        const selected = markdownInput.value.slice(start, end);
        const url = "url";
        const text = selected ? `[${selected}](${url})` : `[](${url})`;
        const urlStart = start + (selected ? selected.length + 3 : 3);
        replaceMarkdownSelection(start, end, text, urlStart, urlStart + url.length);
        break;
      }
      case "strike":
        applyWrap("~~", "~~");
        break;
      case "underline":
        applyWrap("<u>", "</u>");
        break;
      case "undo":
        moveMarkdownHistory(undoEdits, redoEdits);
        break;
      case "redo":
        moveMarkdownHistory(redoEdits, undoEdits);
        break;
      case "paragraph":
        applyPlainParagraph();
        break;
      case "divider": {
        const start = markdownInput.selectionStart;
        const text = "\n\n---\n\n";
        replaceMarkdownSelection(start, start, text, start + text.length, start + text.length);
        break;
      }
      default:
        break;
    }
  }

  function syncCurrentToMarkdown (): void {
    if (!chapters[selected]) return;
    if (mode === "markdown") chapters[selected].markdown = markdownInput.value;
    else if (editor) chapters[selected].markdown = turndown.turndown(editor.getHTML());
    source.value = serializeChapters();
  }

  function setMode (next: "visual" | "markdown", persist = true): void {
    if (next === mode) return;
    syncCurrentToMarkdown();
    writeLocal();
    mode = next;
    source.value = serializeChapters();
    renderModeView();
    if (mode === "visual" && editor) {
      syncing = true;
      editor.commands.setContent(String(marked.parse(chapters[selected]?.markdown ?? "")));
      syncing = false;
      updateCounts();
    }
    if (persist) {
      try { localStorage.setItem(modeKey, mode); } catch { /* ignore */ }
    }
  }

  async function openPreview (): Promise<void> {
    syncCurrentToMarkdown();
    const synopsis = (form.elements.namedItem("novel[synopsis]") as HTMLTextAreaElement | null)?.value ?? "";
    const payload = {
      synopsis,
      chapters: chapters.map((chapter) => ({ id: chapter.id, title: chapter.title, markdown: chapter.markdown ?? "" })),
    };
    try {
      const response = await fetch(previewEndpoint, {
        method: "POST",
        headers: { "Content-Type": "application/json", Accept: "application/json", "X-CSRF-Token": token },
        body: JSON.stringify(payload),
      });
      let result: PreviewResponse = {};
      try { result = await response.json() as PreviewResponse; } catch { /* handled below */ }
      if (!response.ok || !result.chapters) {
        showFormError(result.error || "预览失败，请稍后重试。");
        return;
      }
      previewTabs.replaceChildren();
      const rendered = [{ title: "简介", html: result.synopsis_html ?? "" }, ...result.chapters];
      let current = Math.min(1, rendered.length - 1);
      rendered.forEach((chapter, index) => {
        const button = document.createElement("button");
        button.type = "button";
        button.className = "nv-btn";
        button.textContent = chapter.title;
        if (index === current) button.setAttribute("aria-current", "page");
        button.addEventListener("click", () => {
          current = index;
          previewTabs.querySelectorAll("button").forEach((item) => item.removeAttribute("aria-current"));
          button.setAttribute("aria-current", "page");
          previewBody.innerHTML = chapter.html;
        });
        previewTabs.appendChild(button);
      });
      previewBody.innerHTML = rendered[current]?.html ?? "";
      previewModal.hidden = false;
    } catch {
      showFormError("预览失败，请稍后重试。");
    }
  }

  function fieldValue (field: FormField): string {
    if (field instanceof HTMLInputElement && field.type === "checkbox") return field.checked ? "1" : "0";
    return field.value;
  }

  function restoreField (field: FormField, value: string): void {
    if (field instanceof HTMLInputElement && field.type === "checkbox") field.checked = value === "1";
    else field.value = value;
  }

  function payload (): Record<string, string> {
    source.value = serializeChapters();
    return Object.fromEntries(Array.from(fields, ([key, field]) => [key, fieldValue(field)]));
  }

  function writeLocal (): void {
    if (!storageKey) return;
    try {
      const entry: LocalDraft = {
        v: LOCAL_SCHEMA,
        savedAt: Date.now(),
        baseLockVersion: version.value,
        coverPending: coverDirty || removeDirty,
        needsResolution: conflict !== null,
        coverMode: removeDirty ? "remove" : (coverDirty ? "upload" : null),
        payload: payload(),
      };
      localStorage.setItem(storageKey, JSON.stringify(entry));
      localRevision++;
    } catch { /* 本地存储不可用时静默降级 */ }
  }

  function clearLocal (): void {
    if (!storageKey) return;
    try { localStorage.removeItem(storageKey); } catch { /* ignore */ }
  }

  function clearFormError (): void {
    if (formError) {
      formError.textContent = "";
      formError.hidden = true;
    }
    coverField?.classList.remove("is-error");
    if (coverError) coverError.hidden = true;
  }

  function showFormError (message: string, coverIssue = false): void {
    if (formError) {
      formError.textContent = message;
      formError.hidden = false;
    }
    coverField?.classList.toggle("is-error", coverIssue);
    if (coverError) coverError.hidden = !coverIssue;
  }

  function validAuthorUrl (value: string): boolean {
    const text = value.trim();
    if (!text) return true;
    if (text.length > 500) return false;
    try {
      const parsed = new URL(text);
      return (parsed.protocol === "http:" || parsed.protocol === "https:") && Boolean(parsed.hostname);
    } catch {
      return false;
    }
  }

  function validateAuthorUrl (show = true): boolean {
    if (!authorUrl) return true;
    const valid = validAuthorUrl(authorUrl.value);
    authorUrl.setCustomValidity(valid ? "" : "请输入 http/https 链接。");
    authorUrl.classList.toggle("is-error", !valid && show);
    if (authorUrlError) {
      authorUrlError.hidden = valid || !show;
      authorUrlError.textContent = valid ? "" : "请输入 http/https 链接。";
    }
    return valid;
  }

  function mergePayload (base: Record<string, string>, mine: Record<string, string>, server: Record<string, string>): Record<string, string> {
    const merged: Record<string, string> = { ...server };
    for (const [key, value] of Object.entries(mine)) {
      if (key === "lock_version") continue;
      if (mine[key] !== base[key]) merged[key] = value;
    }
    return merged;
  }

  function applyPayload (data: Record<string, string>): void {
    for (const [key, value] of Object.entries(data)) {
      if (key === "lock_version") continue;
      const field = fields.get(key);
      if (field) restoreField(field, String(value ?? ""));
    }
    if (typeof data.chapters_json === "string") {
      try {
        chapters = normalizeChapters(JSON.parse(data.chapters_json) as Array<Partial<Chapter>>);
        counts = new Map(chapters.map(chapter => [chapter.id, wordCount(String(marked.parse(chapter.markdown ?? "")))]));
        source.value = serializeChapters();
        selected = 0;
        open(0);
        updateCounts();
      } catch { /* 服务端章节异常时保留当前编辑器内容 */ }
    }
    document.dispatchEvent(new CustomEvent("novels:tags-restore"));
  }

  function hideConflict (): void {
    conflict = null;
    if (conflictPanel) conflictPanel.hidden = true;
  }

  function showConflict (state: ConflictState, message: string): void {
    conflict = state;
    if (conflictPanel) conflictPanel.hidden = false;
    if (conflictMessage) conflictMessage.textContent = message;
    status.textContent = "保存冲突，请选择处理方式";
    dirty = true;
    writeLocal();
  }

  function overwriteConflict (): void {
    if (!conflict) return;
    const merged = mergePayload(conflict.base, payload(), conflict.server);
    applyPayload(merged);
    version.value = String(conflict.version);
    basePayload = { ...conflict.server };
    hideConflict();
    clearFormError();
    dirty = true;
    writeLocal();
    queueSave();
  }

  function reloadConflict (): void {
    hideConflict();
    submitting = true;
    clearLocal();
    window.location.reload();
  }

  function readLocal (): LocalDraft | null {
    if (!storageKey) return null;
    try {
      const raw = localStorage.getItem(storageKey);
      if (!raw) return null;
      const parsed = JSON.parse(raw) as Partial<LocalDraft>;
      if (parsed.v !== LOCAL_SCHEMA || !parsed.payload || typeof parsed.payload.chapters_json !== "string") {
        localStorage.removeItem(storageKey);
        console.info("novel-draft: discarded incompatible local draft", storageKey);
        return null;
      }
      JSON.parse(parsed.payload.chapters_json);
      return parsed as LocalDraft;
    } catch {
      try { localStorage.removeItem(storageKey); } catch { /* ignore */ }
      return null;
    }
  }

  function localMatchesServer (entry: LocalDraft): boolean {
    if (entry.coverPending) return false;
    for (const [key, value] of Object.entries(entry.payload)) {
      if (key === "lock_version") continue;
      const field = fields.get(key);
      if (!field) continue;
      if (key === "chapters_json") {
        try {
          if (JSON.stringify(JSON.parse(field.value)) !== JSON.stringify(JSON.parse(value))) return false;
        } catch { return false; }
      } else if (fieldValue(field) !== String(value)) {
        return false;
      }
    }
    return true;
  }

  function applyLocal (entry: LocalDraft): void {
    for (const [key, value] of Object.entries(entry.payload)) {
      if (key === "lock_version") continue;
      const field = fields.get(key);
      if (field) restoreField(field, String(value));
    }
    source.value = String(entry.payload.chapters_json);
    coverDirty = entry.coverMode === "upload";
    removeDirty = entry.coverMode === "remove";
    if (removeDirty) {
      const remove = form.elements.namedItem("novel[remove_cover]") as HTMLInputElement | null;
      if (remove) remove.value = "1";
    }
    dirty = true;
  }

  let restoredConflict: ConflictState | null = null;
  const localEntry = readLocal();
  if (localEntry) {
    if (localMatchesServer(localEntry)) {
      clearLocal();
      console.info("novel-draft: discarded local draft matching server", storageKey);
    } else {
      const versionNote = localEntry.needsResolution || String(localEntry.baseLockVersion) !== String(version.value)
        ? `\n注意：服务端已有更新（本地基于 v${localEntry.baseLockVersion}，当前 v${version.value}）。恢复后保存可能产生冲突。`
        : "";
      const restore = window.confirm(
        `检测到未保存的修改（${new Date(localEntry.savedAt).toLocaleString()}）。\n确定：恢复\n取消：丢弃${versionNote}`,
      );
      if (restore) {
        const server = Object.fromEntries(Array.from(fields, ([key, field]) => [key, fieldValue(field)]));
        applyLocal(localEntry);
        if (versionNote) {
          restoredConflict = { base: server, server, version: Number(version.value) };
        }
        restoredLocal = true;
        console.info("novel-draft: restored", storageKey);
      } else {
        clearLocal();
        console.info("novel-draft: discarded", storageKey);
      }
    }
  }

  chapters = normalizeChapters(JSON.parse(source.value) as Array<Partial<Chapter>>);
  source.value = serializeChapters();
  counts = new Map(chapters.map(chapter => [chapter.id, wordCount(String(marked.parse(chapter.markdown ?? "")))]));

  function updateCounts (): void {
    chapterCount.value = String(counts.get(chapters[selected].id) ?? 0);
    totalCount.value = String(Array.from(counts.values()).reduce((sum, count) => sum + count, 0));
  }

  function markDirty (): void {
    dirty = true;
    if (conflict) {
      status.textContent = "有保存冲突待处理";
      writeLocal();
      return;
    }
    status.textContent = coverDirty || removeDirty ? "正文与封面都尚未保存" : "尚未保存";
    window.clearTimeout(timer);
    window.clearTimeout(retryTimer);
    retryCount = 0;
    writeLocal();
    timer = window.setTimeout(queueSave, 900);
  }

  function markCoverDirty (mode: "upload" | "remove"): void {
    if (mode === "remove") removeDirty = true;
    else coverDirty = true;
    if (conflict) {
      status.textContent = "有保存冲突待处理";
      writeLocal();
      return;
    }
    status.textContent = mode === "remove" ? "移除封面需手动保存" : "封面需手动保存";
    writeLocal();
  }

  function refreshToolbar (instance: Editor): void {
    for (const button of toolbar) {
      const name = button.dataset.editorCommand!;
      if (toggleFormats[name]) button.setAttribute("aria-pressed", String(instance.isActive(toggleFormats[name])));
    }
  }

  function renderList (): void {
    chapterList.replaceChildren(...chapters.map((chapter, index) => {
      const row = document.createElement("li");
      const button = document.createElement("button");
      button.type = "button";
      button.textContent = chapter.title.trim() || "未命名章节";
      button.title = button.textContent;
      if (index === selected) button.setAttribute("aria-current", "true");
      button.addEventListener("click", () => {
        if (index !== selected) open(index);
        chapterTitle.focus();
      });
      row.append(button);
      return row;
    }));
    const disabled: Record<string, boolean> = {
      add: chapters.length >= 200, remove: chapters.length <= 1,
      up: selected === 0, down: selected === chapters.length - 1,
    };
    for (const button of actionButtons) button.disabled = disabled[button.dataset.chapterAction!];
  }

  function open (index: number): void {
    editor?.destroy();
    selected = index;
    const chapter = chapters[index];
    chapterTitle.value = chapter.title;
    resetMarkdownHistory();
    markdownInput.value = chapter.markdown ?? "";
    syncing = true;
    editor = new Editor({
      element: editorMount,
      injectCSS: false,
      extensions: [
        StarterKit.configure({ link: { openOnClick: false }, code: true, codeBlock: true, heading: { levels: [1, 2, 3] } }),
        Image.configure({ inline: false, allowBase64: false }),
      ],
      content: String(marked.parse(chapter.markdown ?? "")),
      editorProps: { attributes: { role: "textbox", "aria-label": "章节正文", "aria-multiline": "true" } },
      onCreate: ({ editor: instance }) => refreshToolbar(instance),
      onSelectionUpdate: ({ editor: instance }) => refreshToolbar(instance),
      onUpdate: ({ editor: instance }) => {
        if (syncing) return;
        const html = instance.getHTML();
        chapter.markdown = turndown.turndown(html);
        counts.set(chapter.id, wordCount(html));
        updateCounts();
        refreshToolbar(instance);
        markDirty();
      },
    });
    syncing = false;
    updateCounts();
    renderList();
    renderModeView();
  }

  async function save (): Promise<boolean> {
    if (!validateAuthorUrl()) {
      status.textContent = "作者链接格式不正确";
      showFormError("作者链接只支持 http/https，且最多 500 个字符。");
      return false;
    }
    dirty = false;
    clearFormError();
    status.textContent = "保存中…";
    const snapshotRevision = localRevision;
    const novel = payload();
    novel.lock_version = version.value;
    const controller = new AbortController();
    abortController = controller;
    const timeout = window.setTimeout(() => controller.abort(), 15_000);
    let responseStatus: number | undefined;
    lastSaveRetryable = false;
    try {
      const response = await fetch(endpoint, {
        method: "PATCH",
        headers: { "Content-Type": "application/json", Accept: "application/json", "X-CSRF-Token": token },
        body: JSON.stringify({ novel }),
        signal: controller.signal,
      });
      responseStatus = response.status;
      let result: SaveResponse = {};
      try { result = await response.json() as SaveResponse; } catch { /* handled below */ }
      if (response.status === 409 && result.conflict && result.server && result.current_version !== undefined) {
        showConflict({
          base: { ...basePayload },
          server: result.server,
          version: Number(result.current_version),
        }, result.error || "另一处已保存更新。请选择处理方式。");
        return false;
      }
      if (!response.ok || result.version === undefined) {
        throw new Error(result.error || (response.status === 409
          ? "保存冲突：服务端已有更新。"
          : "自动保存失败，请手动保存。"));
      }
      version.value = String(result.version);
      retryCount = 0;
      lastSaveRetryable = false;
      basePayload = { ...novel };
      delete basePayload.lock_version;
      if (!dirty && !coverDirty && !removeDirty && localRevision === snapshotRevision) clearLocal();
      status.textContent = dirty
        ? (coverDirty || removeDirty ? "正文已保存，封面需手动保存" : "尚未保存")
        : (coverDirty || removeDirty ? "正文已保存，封面需手动保存" : "已自动保存");
      return true;
    } catch (error) {
      lastSaveRetryable = responseStatus === undefined || responseStatus >= 500;
      const message = controller.signal.aborted
        ? "保存超时，稍后重试…"
        : (error instanceof Error ? error.message : "自动保存失败，请手动保存。");
      if (controller.signal.aborted) lastSaveRetryable = true;
      status.textContent = message;
      dirty = true;
      writeLocal();
      if (responseStatus === 422) showFormError(message, coverDirty || removeDirty || (cover.files?.length ?? 0) > 0);
      return false;
    } finally {
      window.clearTimeout(timeout);
      abortController = undefined;
    }
  }

  function scheduleRetry (): void {
    if (submitting || !dirty) return;
    if (retryCount >= RETRY_DELAYS.length) {
      status.textContent = "自动保存失败，请手动保存。";
      return;
    }
    const delay = RETRY_DELAYS[retryCount];
    retryCount++;
    status.textContent = `保存失败，${Math.round(delay / 1000)} 秒后重试…`;
    window.clearTimeout(retryTimer);
    retryTimer = window.setTimeout(queueSave, delay);
  }

  function queueSave (): void {
    if (saving || submitting || !dirty || conflict) return;
    window.clearTimeout(retryTimer);
    saving = save().then(success => {
      if (success && dirty && !submitting) timer = window.setTimeout(queueSave, 900);
      else if (!success && lastSaveRetryable) scheduleRetry();
    }).finally(() => {
      saving = undefined;
    });
  }

  function sendBeacon (): void {
    if (submitting || !dirty) return;
    writeLocal();
    if (conflict || saving || !navigator.sendBeacon) return;
    if (Date.now() - lastBeaconAt < 1000) return;
    try {
      const novel = payload();
      novel.lock_version = version.value;
      const data = new FormData();
      data.append("authenticity_token", authenticity);
      data.append("novel", JSON.stringify(novel));
      navigator.sendBeacon(beaconEndpoint.toString(), data);
      lastBeaconAt = Date.now();
    } catch { /* 页面离场时静默失败，localStorage 仍保留 */ }
  }

  chapterTitle.addEventListener("input", () => {
    chapters[selected].title = chapterTitle.value;
    const row = chapterList.children[selected].firstElementChild as HTMLButtonElement;
    row.textContent = chapterTitle.value.trim() || "未命名章节";
    markDirty();
  });
  markdownInput.addEventListener("beforeinput", event => {
    if (event.inputType === "historyUndo" || event.inputType === "historyRedo") {
      if (!event.cancelable) return;
      event.preventDefault();
      applyMarkdownCommand(event.inputType === "historyUndo" ? "undo" : "redo");
    } else {
      beforeMarkdownEdit = markdownEdit();
    }
  });
  markdownInput.addEventListener("input", () => {
    const previous = chapters[selected].markdown ?? "";
    const before = beforeMarkdownEdit;
    beforeMarkdownEdit = undefined;
    if (previous === markdownInput.value) return;
    if (!restoringMarkdownEdit) {
      undoEdits.push(before?.value === previous ? before : { value: previous, start: 0, end: 0 });
      if (undoEdits.length > 30) undoEdits.shift();
      redoEdits.length = 0;
    }
    chapters[selected].markdown = markdownInput.value;
    counts.set(chapters[selected].id, wordCount(String(marked.parse(markdownInput.value))));
    updateCounts();
    source.value = serializeChapters();
    markDirty();
  });
  for (const button of modeButtons) {
    button.addEventListener("click", () => setMode(button.dataset.editorMode === "markdown" ? "markdown" : "visual"));
  }
  previewButton.addEventListener("click", () => { void openPreview(); });
  previewModal.querySelector<HTMLButtonElement>("[data-preview-close]")?.addEventListener("click", () => { previewModal.hidden = true; });
  previewModal.addEventListener("click", (event) => {
    if (event.target === previewModal) previewModal.hidden = true;
  });
  document.addEventListener("keydown", (event) => {
    if (event.key === "Escape" && !previewModal.hidden) previewModal.hidden = true;
  });
  for (const button of toolbar) button.addEventListener("click", () => {
    const command = button.dataset.editorCommand!;
    if (mode === "markdown") applyMarkdownCommand(command);
    else if (editor) commands[command]?.(editor);
  });
  markdownInput.addEventListener("keydown", event => {
    if (mode !== "markdown") return;
    if (!(event.ctrlKey || event.metaKey) || event.altKey || event.isComposing) return;
    const key = event.key.toLowerCase();
    const commands: Record<string, string> = { b: "bold", i: "italic", k: "link", u: "underline", z: "undo", y: "redo" };
    const command = event.shiftKey ? (key === "z" ? "redo" : null) : commands[key];
    if (!command) return;
    event.preventDefault();
    applyMarkdownCommand(command);
  });
  for (const button of actionButtons) {
    button.addEventListener("click", () => {
      let target = selected;
      switch (button.dataset.chapterAction) {
        case "add": {
          const id = chapterId();
          chapters.push({ id, title: `第 ${chapters.length + 1} 章`, markdown: "" });
          target = chapters.length - 1;
          break;
        }
        case "remove": {
          if (!window.confirm(`删除章节「${chapters[selected].title}」？`)) return;
          counts.delete(chapters[selected].id);
          chapters.splice(selected, 1);
          target = Math.min(selected, chapters.length - 1);
          break;
        }
        case "up":
        case "down": {
          target = selected + (button.dataset.chapterAction === "up" ? -1 : 1);
          const [chapter] = chapters.splice(selected, 1);
          chapters.splice(target, 0, chapter);
          break;
        }
      }
      open(target);
      if (button.dataset.chapterAction === "add") { chapterTitle.focus(); chapterTitle.select(); }
      else (chapterList.children[target].firstElementChild as HTMLElement).focus();
      markDirty();
    });
  }
  form.addEventListener("input", event => {
    const target = event.target as HTMLElement;
    if (target === authorUrl) validateAuthorUrl();
    if (target.matches("[data-autosave]")) markDirty();
    else if (target.matches("[data-cover-remove]")) markCoverDirty("remove");
    if (target === cover) status.textContent = "封面待上传";
  });
  authorUrl?.addEventListener("blur", () => validateAuthorUrl(true));
  if (authorUrl) validateAuthorUrl(false);
  form.addEventListener("novels:cover-dirty", event => {
    const mode = (event as CustomEvent<{ mode?: string }>).detail?.mode;
    markCoverDirty(mode === "remove" ? "remove" : "upload");
  });
  form.addEventListener("submit", async event => {
    event.preventDefault();
    if (!validateAuthorUrl()) {
      status.textContent = "作者链接格式不正确";
      showFormError("作者链接只支持 http/https，且最多 500 个字符。");
      return;
    }
    window.clearTimeout(timer);
    window.clearTimeout(retryTimer);
    if (submitting) return;
    submitting = true;
    try {
      if (saving) await saving;
      if (conflict) {
        status.textContent = "有保存冲突待处理";
        submitting = false;
        return;
      }
      source.value = serializeChapters();
      clearFormError();
      const submitter = event.submitter as HTMLButtonElement | null;
      const data = new FormData(form);
      if (submitter?.name) data.append(submitter.name, submitter.value);
      const response = await fetch(form.action, {
        method: "PATCH",
        headers: { Accept: "application/json", "X-CSRF-Token": token },
        body: data,
        credentials: "same-origin",
      });
      let result: SaveResponse = {};
      try { result = await response.json() as SaveResponse; } catch { /* handled below */ }
      if (response.status === 409 && result.conflict && result.server && result.current_version !== undefined) {
        showConflict({
          base: { ...basePayload },
          server: result.server,
          version: Number(result.current_version),
        }, result.error || "另一处已保存更新。请选择处理方式。");
        submitting = false;
        return;
      }
      if (!response.ok || result.version === undefined) {
        const message = result.error || "保存失败，请检查后重试。";
        status.textContent = message;
        showFormError(message, response.status === 422 && (coverDirty || removeDirty || (cover.files?.length ?? 0) > 0));
        submitting = false;
        return;
      }
      version.value = String(result.version);
      dirty = false;
      coverDirty = false;
      removeDirty = false;
      clearLocal();
      clearFormError();
      const editUrl = new URL(form.action);
      editUrl.pathname += "/edit";
      window.location.assign(editUrl.toString());
    } catch (error) {
      const message = error instanceof Error ? error.message : "保存失败，请重试。";
      status.textContent = message;
      showFormError(message);
      submitting = false;
    }
  });
  form.addEventListener("keydown", event => {
    if ((event.ctrlKey || event.metaKey) && event.key.toLowerCase() === "s") {
      event.preventDefault();
      queueSave();
    }
  });
  conflictPanel?.querySelector<HTMLButtonElement>("[data-conflict-overwrite]")?.addEventListener("click", overwriteConflict);
  conflictPanel?.querySelector<HTMLButtonElement>("[data-conflict-reload]")?.addEventListener("click", reloadConflict);
  window.addEventListener("beforeunload", event => {
    if (!submitting && (dirty || saving || coverDirty || removeDirty || (cover.files?.length ?? 0) > 0)) event.preventDefault();
  });
  window.addEventListener("pagehide", sendBeacon);
  document.addEventListener("visibilitychange", () => {
    if (document.visibilityState === "hidden") sendBeacon();
  });

  for (const input of form.querySelectorAll<HTMLInputElement>("[data-novel-tag-category]")) {
    addTagSuggestions(input, studio.dataset.tagUrl!);
  }
  open(0);
  studio.hidden = false;
  if (restoredConflict) showConflict(restoredConflict, "本地草稿与服务器版本不同。请确认如何处理，再保存。");
  if (restoredLocal && !restoredConflict) {
    status.textContent = coverDirty || removeDirty
      ? (removeDirty ? "已恢复本地草稿；移除封面需手动保存" : "已恢复本地草稿；封面需重新选择")
      : "已恢复本地草稿，尚未保存";
    const hint = form.querySelector<HTMLElement>("[data-cover-hint]");
    if (hint && (coverDirty || removeDirty)) {
      hint.textContent = removeDirty
        ? "本地草稿包含移除封面操作，请手动保存。"
        : "本地草稿包含未保存的封面，请重新选择图片并手动保存。";
      hint.dataset.kind = "err";
    }
    window.setTimeout(() => document.dispatchEvent(new CustomEvent("novels:tags-restore")), 0);
  }
}

function addTagSuggestions (input: HTMLInputElement, path: string): void {
  const suggestions = input.nextElementSibling!;
  let timer: number;
  input.addEventListener("input", () => {
    window.clearTimeout(timer);
    suggestions.replaceChildren();
    const query = input.value.split(/[\s,，]+/u).at(-1);
    if (!query) return;

    timer = window.setTimeout(async () => {
      const typed = input.value;
      const url = new URL(path, window.location.origin);
      url.search = new URLSearchParams({ category: input.dataset.novelTagCategory!, q: query }).toString();
      try {
        const response = await fetch(url, { headers: { Accept: "application/json" } });
        if (!response.ok) return;
        const tags = await response.json() as { name: string }[];
        if (input.value !== typed || document.activeElement !== input) return;
        const existing = typed.split(/[\s,，]+/u).slice(0, -1);
        for (const { name } of tags.filter(tag => !existing.includes(tag.name)).slice(0, 6)) {
          const button = document.createElement("button");
          button.type = "button";
          button.className = "st-button";
          button.textContent = name;
          button.addEventListener("click", () => {
            input.value = [...existing, name].join(" ") + " ";
            input.focus();
            input.dispatchEvent(new Event("input", { bubbles: true }));
          });
          suggestions.append(button);
        }
      } catch { /* Manual tags remain available if lookup fails. */ }
    }, 250);
  });
}
