// @vitest-environment jsdom
import { describe, expect, it } from "vitest";
import { renderToFragment } from "../js/render-core";

describe("renderToFragment", () => {
  // 見出しがh1として描画される
  it("Markdownの見出しをh1にする", () => {
    const fragment = renderToFragment("# Hello");
    expect(fragment.querySelector("h1")?.textContent).toBe("Hello");
  });

  // scriptはサニタイズで除かれる
  it("scriptを取り除く", () => {
    const fragment = renderToFragment("<script>alert(1)</script>ok");
    expect(fragment.querySelector("script")).toBeNull();
  });

  // hrefのないaは中身の文字に置き換わる
  it("hrefのないaを文字に置き換える", () => {
    const fragment = renderToFragment("<a>bare</a>");
    expect(fragment.querySelector("a")).toBeNull();
    expect(fragment.textContent).toContain("bare");
  });

  // 画像のsrcは書き換えずそのまま残る
  it("画像のsrcをそのまま残す", () => {
    const fragment = renderToFragment("![alt](images/a.png)");
    expect(fragment.querySelector("img")?.getAttribute("src")).toBe(
      "images/a.png",
    );
  });
});
