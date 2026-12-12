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
  const svgElement = container.querySelector("svg");
  if (svgElement) {
    fixToViewBoxSize(svgElement);
  }
  const rect = svgElement?.getBoundingClientRect();
  return { width: rect?.width ?? 0, height: rect?.height ?? 0 };
}

function fixToViewBoxSize(svg: SVGSVGElement): void {
  const [, , width, height] = (svg.getAttribute("viewBox") ?? "")
    .trim()
    .split(/[\s,]+/)
    .map(Number);
  if (!(width > 0 && height > 0)) {
    return;
  }
  svg.setAttribute("width", String(width));
  svg.setAttribute("height", String(height));
  svg.style.maxWidth = "none";
}
