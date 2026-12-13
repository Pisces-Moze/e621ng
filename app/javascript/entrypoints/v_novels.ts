import State from "@/utility/StateUtils";

State.onReady(() => {
  const form = document.querySelector<HTMLFormElement>("#novel-editor");
  if (form) void import("@/pages/novels/Studio").then(({ default: start }) => start(form)).catch(() => {
    document.getElementById("novel-save-status")!.textContent = "编辑器加载失败，请刷新。";
  });
});
