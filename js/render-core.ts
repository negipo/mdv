import DOMPurify from "dompurify";
import mermaid from "mermaid";
import { renderMarkdown, setShikiTheme } from "./markdown";

mermaid.initialize({ startOnLoad: false, theme: "default" });

export function renderToFragment(markdown: string): DocumentFragment {
  const template = document.createElement("template");
  template.innerHTML = DOMPurify.sanitize(renderMarkdown(markdown));

  for (const a of template.content.querySelectorAll(
    "a:not([href]), a[href='']",
  )) {
    a.replaceWith(a.textContent ?? "");
  }

  return template.content;
}

export async function runMermaid(container: ParentNode): Promise<void> {
  const nodes = container.querySelectorAll<HTMLElement>("pre.mermaid");
  if (nodes.length > 0) {
    await mermaid.run({ nodes });
  }
}

export function applyRenderTheme(theme: "light" | "dark"): void {
  setShikiTheme(
    theme === "dark" ? "github-dark-default" : "github-light-default",
  );

  mermaid.initialize({
    startOnLoad: false,
    theme: theme === "dark" ? "dark" : "default",
  });
}
