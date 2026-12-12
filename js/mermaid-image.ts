import mermaid from "mermaid";

mermaid.initialize({ startOnLoad: false, theme: "default" });

export class MermaidSyntaxError extends Error {}

export async function renderMermaidImage(
  source: string,
  container: HTMLElement,
): Promise<{ width: number; height: number }> {
  try {
    await mermaid.parse(source);
  } catch (error) {
    const message = error instanceof Error ? error.message : String(error);
    throw new MermaidSyntaxError(message.split("\n")[0]);
  }

  const { svg } = await mermaid.render("mermaid-image-svg", source);
  container.innerHTML = svg;
  const rect = container.querySelector("svg")?.getBoundingClientRect();
  return { width: rect?.width ?? 0, height: rect?.height ?? 0 };
}
