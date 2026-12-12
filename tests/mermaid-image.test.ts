// @vitest-environment jsdom
import { beforeEach, describe, expect, it, vi } from "vitest";

const { parse, render } = vi.hoisted(() => ({
  parse: vi.fn(),
  render: vi.fn(),
}));

vi.mock("mermaid", () => ({
  default: { initialize: vi.fn(), parse, render },
}));

import { MermaidSyntaxError, renderMermaidImage } from "../js/mermaid-image";

describe("renderMermaidImage", () => {
  beforeEach(() => {
    parse.mockReset();
    render.mockReset();
  });

  // 構文エラーのときはMermaidSyntaxErrorで拒否し、描画しない
  it("parseが失敗したらMermaidSyntaxErrorを投げてrenderを呼ばない", async () => {
    parse.mockRejectedValue(new Error("Parse error on line 2\nsecond line"));
    const el = document.createElement("div");

    const result = renderMermaidImage("graph LR\nA-->", el);

    await expect(result).rejects.toBeInstanceOf(MermaidSyntaxError);
    await expect(result).rejects.toThrow("Parse error on line 2");
    expect(render).not.toHaveBeenCalled();
  });

  // 成功したらcontainerにsvgが入る
  it("renderが返したsvgをcontainerに入れる", async () => {
    parse.mockResolvedValue({ diagramType: "flowchart" });
    render.mockResolvedValue({
      svg: '<svg xmlns="http://www.w3.org/2000/svg"><g/></svg>',
    });
    const el = document.createElement("div");

    const size = await renderMermaidImage("graph LR\nA-->B", el);

    expect(el.querySelector("svg")).not.toBeNull();
    expect(size).toEqual({ width: 0, height: 0 });
  });

  // svgはviewBoxの大きさで固定し、親の幅に合わせて縮まないようにする
  it("svgの幅と高さをviewBoxの値にしてmax-widthを外す", async () => {
    parse.mockResolvedValue({ diagramType: "flowchart" });
    render.mockResolvedValue({
      svg: '<svg xmlns="http://www.w3.org/2000/svg" width="100%" viewBox="-50 -10 3294.5 70" style="max-width: 3294.5px;"><g/></svg>',
    });
    const el = document.createElement("div");

    await renderMermaidImage("graph LR\nA-->B", el);

    const svg = el.querySelector("svg");
    expect(svg?.getAttribute("width")).toBe("3294.5");
    expect(svg?.getAttribute("height")).toBe("70");
    expect(svg?.style.maxWidth).toBe("none");
  });
});
