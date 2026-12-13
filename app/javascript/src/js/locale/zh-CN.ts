import { labels } from "./zh-CN-labels";

// Keep usernames, tags, post descriptions, comments, wiki text and other authored content intact.
const authored = [
  "script", "style", "textarea", "pre", "code", "[contenteditable]", "[translate='no']",
  ".dtext-container", ".dtext", ".post-preview", ".post-thumbnail", ".tag-type-0", ".tag-type-1",
  ".tag-type-3", ".tag-type-4", ".tag-type-5", ".tag-type-6", ".tag-type-7", ".tag-type-8",
  "[data-tag-name]", ".avatar-name", ".user-name", "a[href^='/users/'][class*='user']",
  ".mirror-description", ".mirror-tags", "a[href^='/forum_topics/']", "a[href^='/wiki_pages/']",
].join(",");

const attributes = ["title", "aria-label", "placeholder", "alt"] as const;
const submitCommands = new Set(["Test", "Fix", "Delete", "Submit"]);

// Counter-style labels carry a number, so an exact-match catalog cannot cover them.
const patterns: [RegExp, string][] = [
  [/^Posts \((\d[\d,]*)\)$/, "作品（$1）"],
  [/^Uploads \((\d+)\)$/, "上传作品（$1）"],
  [/^Messages (\d+)$/, "私信 $1"],
  [/^(\d[\d,]*) posts?$/, "$1 个作品"],
  [/^(\d[\d,]*) comments?$/, "$1 条评论"],
  [/^Page (\d+)$/, "第 $1 页"],
  [/^Joined (.+)$/, "加入于 $1"],
];

function localized(value: string): string {
  const key = value.trim().replace(/\s+/g, " ");
  const withoutColon = key.endsWith(":") ? labels.get(key.slice(0, -1)) : undefined;
  let replacement = labels.get(key) ?? (withoutColon ? `${withoutColon}：` : undefined);

  if (!replacement && key.length < 40 && /\d/.test(key)) {
    for (const [pattern, output] of patterns) {
      const match = pattern.exec(key);
      if (match) {
        replacement = output.replace(/\$(\d)/g, (_, index) => match[Number(index)] ?? "");
        break;
      }
    }
  }

  return replacement ? value.replace(/\S[\s\S]*\S|\S/, replacement) : value;
}

function translate(node: Node): void {
  if (node instanceof Text) {
    const parent = node.parentElement;
    if (!parent || parent.closest(authored)) return;

    const value = localized(node.data);
    if (value === node.data) return;
    if (parent instanceof HTMLOptionElement && !parent.hasAttribute("value")) {
      parent.setAttribute("value", parent.value);
    }
    node.data = value;
  } else if (node instanceof Element) {
    if (node.closest(authored)) return;

    for (const attribute of attributes) {
      const previous = node.getAttribute(attribute);
      if (previous) {
        const value = localized(previous);
        if (value !== previous) node.setAttribute(attribute, value);
      }
    }
    if (node instanceof HTMLInputElement && /^(submit|reset|button)$/.test(node.type)) {
      // Some staff controllers dispatch on the literal submitted commit value.
      if (node.name !== "commit" || !submitCommands.has(node.value)) node.value = localized(node.value);
    }
  }
}

function translateTree(root: Node): void {
  translate(root);
  if (!(root instanceof Element) || root.closest(authored)) return;

  const walker = document.createTreeWalker(root, NodeFilter.SHOW_ELEMENT | NodeFilter.SHOW_TEXT, {
    acceptNode(node) {
      return node instanceof Element && node.matches(authored) ? NodeFilter.FILTER_REJECT : NodeFilter.FILTER_ACCEPT;
    },
  });
  while (walker.nextNode()) translate(walker.currentNode);
}

export function installZhCN(): void {
  const locale = document.body.dataset.uiLocale || document.documentElement.lang;
  if (locale.toLowerCase() !== "zh-cn") return;

  translateTree(document.body);
  document.title = document.title.split(" - ").map(localized).join(" - ");
  new MutationObserver(changes => {
    for (const change of changes) {
      if (change.type === "childList") change.addedNodes.forEach(translateTree);
      else translate(change.target);
    }
  }).observe(document.body, {
    subtree: true, childList: true, characterData: true, attributes: true, attributeFilter: [...attributes],
  });
}
