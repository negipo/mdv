import { MermaidSyntaxError, renderMermaidImage } from "./mermaid-image";

type RenderResult =
  | { ok: true; width: number; height: number }
  | { ok: false; kind: "syntax" | "failed"; message: string };

declare global {
  interface Window {
    renderMermaidImage: (source: string) => Promise<RenderResult>;
  }
}

window.renderMermaidImage = async (source) => {
  const container = document.getElementById("diagram");
  if (!container) {
    return { ok: false, kind: "failed", message: "#diagram not found" };
  }
  try {
    const { width, height } = await renderMermaidImage(source, container);
    return { ok: true, width, height };
  } catch (error) {
    return {
      ok: false,
      kind: error instanceof MermaidSyntaxError ? "syntax" : "failed",
      message: error instanceof Error ? error.message : String(error),
    };
  }
};
