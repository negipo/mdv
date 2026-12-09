// @vitest-environment jsdom
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

vi.mock("../js/markdown", async (importOriginal) => {
  const actual = await importOriginal<typeof import("../js/markdown")>();
  return { ...actual, initHighlighter: () => Promise.resolve() };
});

const renderControl = vi.hoisted(() => ({ failNext: false }));

vi.mock("../js/render-core", async (importOriginal) => {
  const actual = await importOriginal<typeof import("../js/render-core")>();
  return {
    ...actual,
    runMermaid: async (container: ParentNode) => {
      if (renderControl.failNext) {
        renderControl.failNext = false;
        throw new Error("mermaid syntax error");
      }
      await actual.runMermaid(container);
    },
  };
});

import {
  fetchDoc,
  neutralizeLocalReferences,
  showDocument,
  showGone,
  start,
} from "../js/share-page";

function response(status: number, body?: unknown): Response {
  return new Response(body === undefined ? null : JSON.stringify(body), {
    status,
  });
}

describe("neutralizeLocalReferences", () => {
  // ローカル画像は説明文に置き換え、外部画像は残す
  it("ローカル画像を説明文に置き換える", () => {
    const root = document.createElement("div");
    root.innerHTML =
      '<img src="images/a.png" alt="図A"><img src="../b.png" alt=""><img src="https://example.com/c.png" alt="C">';
    neutralizeLocalReferences(root);
    expect(root.querySelectorAll("img").length).toBe(1);
    expect(root.querySelector("img")?.getAttribute("src")).toBe(
      "https://example.com/c.png",
    );
    expect(
      [...root.querySelectorAll("span.local-image")].map((e) => e.textContent),
    ).toEqual(["図A", "image"]);
  });

  // data:の画像は残す
  it("data:の画像を残す", () => {
    const root = document.createElement("div");
    root.innerHTML = '<img src="data:image/png;base64,AAAA" alt="d">';
    neutralizeLocalReferences(root);
    expect(root.querySelectorAll("img").length).toBe(1);
  });

  // ローカルリンクはaを外して中身を残す
  it("ローカルリンクのaを外して子ノードを残す", () => {
    const root = document.createElement("div");
    root.innerHTML = '<a href="other.md"><em>x</em></a>';
    neutralizeLocalReferences(root);
    expect(root.querySelector("a")).toBeNull();
    expect(root.querySelector("em")?.textContent).toBe("x");
  });

  // 外部リンクは別タブで開く
  it("外部リンクにtargetとrelを付ける", () => {
    const root = document.createElement("div");
    root.innerHTML = '<a href="https://example.com">e</a>';
    neutralizeLocalReferences(root);
    const a = root.querySelector("a");
    expect(a?.getAttribute("target")).toBe("_blank");
    expect(a?.getAttribute("rel")).toBe("noopener noreferrer");
  });

  // ページ内リンクは触らない
  it("ページ内リンクをそのまま残す", () => {
    const root = document.createElement("div");
    root.innerHTML = '<a href="#sec">s</a>';
    neutralizeLocalReferences(root);
    const a = root.querySelector("a");
    expect(a?.getAttribute("href")).toBe("#sec");
    expect(a?.hasAttribute("target")).toBe(false);
  });
});

describe("fetchDoc", () => {
  // 200は文書を返す
  it("200でokと文書を返す", async () => {
    const doc = { name: "p.md", markdown: "# A" };
    const fetchFn = vi.fn().mockResolvedValue(response(200, doc));
    expect(await fetchDoc(fetchFn)).toEqual({ kind: "ok", doc });
    expect(fetchFn.mock.calls[0][0]).toBe("doc");
    expect(fetchFn.mock.calls[0][1]).toEqual({
      cache: "no-store",
      signal: expect.any(AbortSignal),
    });
  });

  // 応答しない取得は10000ms後に中止してerrorにする
  it("終わらない取得を10000ms後に中止してerrorを返す", async () => {
    vi.useFakeTimers();
    try {
      const fetchFn = vi.fn().mockReturnValue(new Promise<Response>(() => {}));
      let settled: unknown = null;
      const pending = fetchDoc(fetchFn).then((result) => {
        settled = result;
        return result;
      });
      await vi.advanceTimersByTimeAsync(9999);
      expect(settled).toBeNull();
      await vi.advanceTimersByTimeAsync(1);
      expect(await pending).toEqual({ kind: "error" });
      expect((fetchFn.mock.calls[0][1] as RequestInit).signal?.aborted).toBe(
        true,
      );
    } finally {
      vi.useRealTimers();
    }
  });

  // 期限内に終わった取得はタイマーを残さない
  it("期限内に終わった取得はタイマーを残さない", async () => {
    vi.useFakeTimers();
    try {
      const doc = { name: "p.md", markdown: "# A" };
      const fetchFn = vi.fn().mockResolvedValue(response(200, doc));
      expect(await fetchDoc(fetchFn)).toEqual({ kind: "ok", doc });
      expect(vi.getTimerCount()).toBe(0);
    } finally {
      vi.useRealTimers();
    }
  });

  // 404は共有終了
  it("404でgoneを返す", async () => {
    const fetchFn = vi.fn().mockResolvedValue(response(404));
    expect(await fetchDoc(fetchFn)).toEqual({ kind: "gone" });
  });

  // 503は一時的な失敗
  it("503でerrorを返す", async () => {
    const fetchFn = vi.fn().mockResolvedValue(response(503));
    expect(await fetchDoc(fetchFn)).toEqual({ kind: "error" });
  });

  // 例外もerror
  it("fetchFnが例外を投げるとerrorを返す", async () => {
    const fetchFn = vi.fn().mockRejectedValue(new Error("offline"));
    expect(await fetchDoc(fetchFn)).toEqual({ kind: "error" });
  });
});

describe("showDocument / showGone", () => {
  // 文書を描画してタイトルを更新する
  it("見出しを描画しタイトルをnameにする", async () => {
    const container = document.createElement("div");
    await showDocument(container, {
      name: "p.md",
      markdown: "# A\n\n![x](local.png)",
    });
    expect(container.querySelector("h1")).not.toBeNull();
    expect(document.title).toBe("p.md");
    expect(container.querySelector("img")).toBeNull();
  });

  // 共有終了の表示
  it("共有終了の文言を表示する", () => {
    const container = document.createElement("div");
    showGone(container);
    expect(container.textContent).toBe("This document is no longer shared.");
    expect(container.querySelector("p.share-gone")).not.toBeNull();
  });
});

describe("start", () => {
  class FakeEventSource {
    static readonly CLOSED = 2;
    static instances: FakeEventSource[] = [];
    listeners = new Map<string, () => void>();
    readyState = 1;
    close = vi.fn();
    constructor(public url: string) {
      FakeEventSource.instances.push(this);
    }
    addEventListener(type: string, fn: () => void) {
      this.listeners.set(type, fn);
    }
    emit(type: string) {
      this.listeners.get(type)?.();
    }
  }

  let fetchMock: ReturnType<typeof vi.fn>;
  let visibilityListeners: EventListenerOrEventListenerObject[] = [];
  let currentBody: () => Response;

  const realSetTimeout = setTimeout;

  const flush = async () => {
    for (let i = 0; i < 20; i++) {
      await new Promise((r) => realSetTimeout(r, 0));
    }
  };

  const docUrls = () => fetchMock.mock.calls.filter((c) => c[0] === "doc");

  const setVisibility = (state: DocumentVisibilityState) => {
    Object.defineProperty(document, "visibilityState", {
      configurable: true,
      get: () => state,
    });
  };

  const changeVisibility = (state: DocumentVisibilityState) => {
    setVisibility(state);
    document.dispatchEvent(new Event("visibilitychange"));
  };

  beforeEach(() => {
    FakeEventSource.instances = [];
    renderControl.failNext = false;
    document.body.innerHTML = '<div id="content"></div>';
    currentBody = () => response(200, { name: "p.md", markdown: "# First" });
    fetchMock = vi.fn().mockImplementation(async () => currentBody());
    visibilityListeners = [];
    const original = document.addEventListener.bind(document);
    vi.spyOn(document, "addEventListener").mockImplementation(
      (type: string, listener: EventListenerOrEventListenerObject) => {
        visibilityListeners.push(listener);
        original(type, listener);
      },
    );
    vi.stubGlobal("fetch", fetchMock);
    vi.stubGlobal("EventSource", FakeEventSource);
    vi.stubGlobal(
      "matchMedia",
      vi.fn().mockReturnValue({
        matches: false,
        addEventListener: vi.fn(),
      }),
    );
  });

  afterEach(() => {
    for (const listener of visibilityListeners) {
      document.removeEventListener("visibilitychange", listener);
    }
    Reflect.deleteProperty(document, "visibilityState");
    vi.useRealTimers();
    vi.restoreAllMocks();
    vi.unstubAllGlobals();
  });

  // 起動時に取得して描画し、eventsに接続する
  it("起動時に取得して描画する", async () => {
    start();
    await flush();
    expect(document.querySelector("#content h1")?.textContent).toBe("First");
    expect(FakeEventSource.instances[0].url).toBe("events");
    expect(document.documentElement.dataset.theme).toBe("light");
  });

  // 画面が見えるようになったら取り直す
  it("visibilitychangeのvisibleで再取得する", async () => {
    start();
    await flush();
    const before = docUrls().length;
    document.dispatchEvent(new Event("visibilitychange"));
    await flush();
    expect(docUrls().length).toBe(before + 1);
  });

  // changeイベントで取り直す
  it("changeイベントで再取得する", async () => {
    start();
    await flush();
    const before = docUrls().length;
    FakeEventSource.instances[0].emit("change");
    await flush();
    expect(docUrls().length).toBe(before + 1);
  });

  // 内容が変わったら描き直す
  it("markdownが変わると描き直す", async () => {
    start();
    await flush();
    currentBody = () => response(200, { name: "p.md", markdown: "# Second" });
    FakeEventSource.instances[0].emit("change");
    await flush();
    expect(document.querySelector("#content h1")?.textContent).toBe("Second");
  });

  // 一時的な失敗では今の表示を保つ
  it("503のあとも前の表示が残る", async () => {
    start();
    await flush();
    currentBody = () => response(503);
    FakeEventSource.instances[0].emit("change");
    await flush();
    expect(document.querySelector("#content h1")?.textContent).toBe("First");
  });

  // 共有終了後はEventSourceを閉じて取得しない
  it("404のあとEventSourceを閉じ以後は取得しない", async () => {
    start();
    await flush();
    currentBody = () => response(404);
    FakeEventSource.instances[0].emit("change");
    await flush();
    expect(FakeEventSource.instances[0].close).toHaveBeenCalled();
    expect(document.querySelector("#content")?.textContent).toBe(
      "This document is no longer shared.",
    );
    const before = docUrls().length;
    document.dispatchEvent(new Event("visibilitychange"));
    FakeEventSource.instances[0].emit("change");
    await flush();
    expect(docUrls().length).toBe(before);
  });

  // 最初の描画が失敗してもEventSourceは開き、次のchangeで描画できる
  it("描画が失敗してもEventSourceを開き次のchangeで描画する", async () => {
    renderControl.failNext = true;
    start();
    await flush();
    expect(FakeEventSource.instances.length).toBe(1);
    currentBody = () => response(200, { name: "p.md", markdown: "# Fixed" });
    FakeEventSource.instances[0].emit("change");
    await flush();
    expect(document.querySelector("#content h1")?.textContent).toBe("Fixed");
  });

  // goneイベントで共有終了を表示しEventSourceを閉じる
  it("goneイベントで共有終了の文言を表示しEventSourceを閉じる", async () => {
    start();
    await flush();
    FakeEventSource.instances[0].emit("gone");
    await flush();
    expect(document.querySelector("#content")?.textContent).toBe(
      "This document is no longer shared.",
    );
    expect(FakeEventSource.instances[0].close).toHaveBeenCalled();
  });

  // errorイベントでdocを取り直し、404なら共有終了を表示する
  it("errorイベントで再取得し404なら共有終了を表示する", async () => {
    start();
    await flush();
    const before = docUrls().length;
    currentBody = () => response(404);
    FakeEventSource.instances[0].emit("error");
    await flush();
    expect(docUrls().length).toBe(before + 1);
    expect(document.querySelector("#content")?.textContent).toBe(
      "This document is no longer shared.",
    );
  });

  // EventSourceがCLOSEDならerrorのあと2000ms後に1つだけ開き直す
  it("CLOSEDのerrorでは2000ms後にEventSourceを1つだけ開き直す", async () => {
    start();
    await flush();
    vi.useFakeTimers();
    FakeEventSource.instances[0].readyState = FakeEventSource.CLOSED;
    FakeEventSource.instances[0].emit("error");
    FakeEventSource.instances[0].emit("error");
    await flush();
    vi.advanceTimersByTime(1999);
    expect(FakeEventSource.instances.length).toBe(1);
    vi.advanceTimersByTime(1);
    expect(FakeEventSource.instances.length).toBe(2);
    expect(FakeEventSource.instances[1].url).toBe("events");
    vi.advanceTimersByTime(10000);
    expect(FakeEventSource.instances.length).toBe(2);
  });

  // errorイベントの再取得が通信失敗なら今の表示を保つ
  it("errorイベントの再取得が通信失敗なら前の表示が残る", async () => {
    start();
    await flush();
    fetchMock.mockImplementation(async () => {
      throw new TypeError("Failed to fetch");
    });
    FakeEventSource.instances[0].emit("error");
    await flush();
    expect(document.querySelector("#content h1")?.textContent).toBe("First");
  });

  // 最初の取得が503でもEventSourceは開く
  it("最初の取得が503でもEventSourceを開く", async () => {
    currentBody = () => response(503);
    start();
    await flush();
    expect(FakeEventSource.instances.length).toBe(1);
  });

  // 裏に回ったタブは変更通知の接続を閉じる
  it("hiddenになるとEventSourceを閉じる", async () => {
    start();
    await flush();
    changeVisibility("hidden");
    await flush();
    expect(FakeEventSource.instances[0].close).toHaveBeenCalled();
  });

  // 前面に戻ったタブは変更通知の接続を開き直す
  it("hiddenからvisibleに戻るとEventSourceを開き直す", async () => {
    start();
    await flush();
    changeVisibility("hidden");
    await flush();
    changeVisibility("visible");
    await flush();
    expect(FakeEventSource.instances.length).toBe(2);
    expect(FakeEventSource.instances[1].url).toBe("events");
  });

  // 接続中のまま前面に戻っても接続を増やさない
  it("visibleのvisibilitychangeが続いてもEventSourceを増やさない", async () => {
    start();
    await flush();
    changeVisibility("visible");
    await flush();
    expect(FakeEventSource.instances.length).toBe(1);
  });

  // 裏にいる間は再接続の予約を取り消す
  it("CLOSEDのerrorのあとhiddenになると2000ms後も開き直さない", async () => {
    start();
    await flush();
    vi.useFakeTimers();
    FakeEventSource.instances[0].readyState = FakeEventSource.CLOSED;
    FakeEventSource.instances[0].emit("error");
    await flush();
    changeVisibility("hidden");
    vi.advanceTimersByTime(10000);
    expect(FakeEventSource.instances.length).toBe(1);
  });

  // 共有終了後は前面に戻っても接続しない
  it("共有終了後はvisibleに戻ってもEventSourceを開かない", async () => {
    start();
    await flush();
    FakeEventSource.instances[0].emit("gone");
    await flush();
    changeVisibility("hidden");
    changeVisibility("visible");
    await flush();
    expect(FakeEventSource.instances.length).toBe(1);
  });

  // 裏で開かれたタブは前面に来るまで接続しない
  it("起動時にhiddenならEventSourceを開かずvisibleで開く", async () => {
    setVisibility("hidden");
    start();
    await flush();
    expect(docUrls().length).toBe(1);
    expect(FakeEventSource.instances.length).toBe(0);
    changeVisibility("visible");
    await flush();
    expect(FakeEventSource.instances.length).toBe(1);
  });

  // errorの再取得中に裏へ回ったら、取得後も再接続を予約しない
  it("errorの再取得中にhiddenになると再接続しない", async () => {
    start();
    await flush();
    let release: () => void = () => {};
    fetchMock.mockImplementation(
      () =>
        new Promise<Response>((resolve) => {
          release = () => resolve(response(503));
        }),
    );
    FakeEventSource.instances[0].readyState = FakeEventSource.CLOSED;
    FakeEventSource.instances[0].emit("error");
    await flush();
    changeVisibility("hidden");
    vi.useFakeTimers();
    release();
    await vi.advanceTimersByTimeAsync(10000);
    expect(FakeEventSource.instances.length).toBe(1);
  });
});
