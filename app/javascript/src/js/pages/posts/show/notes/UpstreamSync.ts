import Note from "./Note";
import NoteUtilities from "./NoteUtilities";
import type { NoteServerAttributes } from "./Types";

export default function refreshUpstreamNotes (): void {
  const staging = document.getElementById("note-staging");
  const url = staging?.dataset.upstreamNotesUrl;
  const md5 = staging?.dataset.upstreamMd5;
  if (!url || new URL(url, location.href).origin !== location.origin) return;
  const abort = new AbortController();
  window.addEventListener("pagehide", () => abort.abort(), { once: true });
  let attempts = 0;
  async function refresh (): Promise<void> {
    if (abort.signal.aborted || attempts++ >= 10) return;
    if (document.hidden || NoteUtilities.editing) return;
    try {
      const response = await fetch(url!, { headers: { Accept: "application/json" }, signal: abort.signal });
      if (!response.ok) return;
      const data = await response.json();
      if (!md5 || data.md5 !== md5 || !Array.isArray(data.notes)) return;
      if (!NoteUtilities.editing) {
        for (const id of data.inactive_ids || []) Note.getByID(String(id))?.destroy();
        for (const attrs of data.notes as Array<NoteServerAttributes & { html: string }>) {
          const existing = Note.getByID(String(attrs.id));
          if (existing) existing.applyServerData(attrs, attrs.html);
          else new Note({ ...attrs, id: String(attrs.id), content: attrs.body });
        }
      }
      if (data.pending) window.setTimeout(() => { void refresh(); }, 2_000);
    } catch { /* The locally persisted translation remains usable offline. */ }
  }
  void refresh();
}
