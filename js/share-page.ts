import { initHighlighter } from "./markdown";
import { applyRenderTheme, renderToFragment, runMermaid } from "./render-core";

export interface SharedDoc {
  name: string;
  markdown: string;
}

export type FetchResult =
  | { kind: "ok"; doc: SharedDoc }
  | { kind: "gone" }
  | { kind: "error" };

const FETCH_TIMEOUT_MS = 10_000;

async function requestDoc(
  fetchFn: typeof fetch,
  signal: AbortSignal,
): Promise<FetchResult> {
  try {
    const response = await fetchFn("doc", { cache: "no-store", signal });
    if (response.status === 404) {
      return { kind: "gone" };
    }
    if (response.status !== 200) {
      return { kind: "error" };
    }
    return { kind: "ok", doc: (await response.json()) as SharedDoc };
  } catch {
    return { kind: "error" };
  }
}

export async function fetchDoc(
  fetchFn: typeof fetch = fetch,
): Promise<FetchResult> {
  const controller = new AbortController();
  let timer: ReturnType<typeof setTimeout> | undefined;
  const timedOut = new Promise<FetchResult>((resolve) => {
    timer = setTimeout(() => {
      controller.abort();
      resolve({ kind: "error" });
    }, FETCH_TIMEOUT_MS);
  });
  try {
    return await Promise.race([
      requestDoc(fetchFn, controller.signal),
      timedOut,
    ]);
  } finally {
    clearTimeout(timer);
  }
}

const REMOTE_IMAGE = /^(https?:|data:)/i;
const REMOTE_LINK = /^https?:/i;

export function neutralizeLocalReferences(root: ParentNode): void {
  for (const img of root.querySelectorAll("img")) {
    if (REMOTE_IMAGE.test(img.getAttribute("src") ?? "")) {
      continue;
    }
    const span = document.createElement("span");
    span.className = "local-image";
    span.textContent = img.getAttribute("alt") || "image";
    img.replaceWith(span);
  }

  for (const a of root.querySelectorAll("a[href]")) {
    const href = a.getAttribute("href") ?? "";
    if (REMOTE_LINK.test(href)) {
      a.setAttribute("target", "_blank");
      a.setAttribute("rel", "noopener noreferrer");
    } else if (!href.startsWith("#")) {
      a.replaceWith(...a.childNodes);
    }
  }
}

export async function showDocument(
  container: HTMLElement,
  doc: SharedDoc,
): Promise<void> {
  const fragment = renderToFragment(doc.markdown);
  neutralizeLocalReferences(fragment);
  container.replaceChildren(fragment);
  document.title = doc.name;
  await runMermaid(container);
}

export function showGone(container: HTMLElement): void {
  const p = document.createElement("p");
  p.className = "share-gone";
  p.textContent = "This document is no longer shared.";
  container.replaceChildren(p);
}

export function start(): void {
  const container = document.getElementById("content") as HTMLElement;
  const darkQuery = matchMedia("(prefers-color-scheme: dark)");
  let lastDoc: SharedDoc | null = null;
  let fetching = false;
  let refetchRequested = false;
  let gone = false;
  let source: EventSource | null = null;
  let reopenTimer: ReturnType<typeof setTimeout> | null = null;

  const applyTheme = () => {
    const theme = darkQuery.matches ? "dark" : "light";
    document.documentElement.dataset.theme = theme;
    applyRenderTheme(theme);
  };

  const markGone = () => {
    gone = true;
    source?.close();
    showGone(container);
  };

  const refresh = async () => {
    if (gone) {
      return;
    }
    if (fetching) {
      refetchRequested = true;
      return;
    }
    fetching = true;
    try {
      const result = await fetchDoc();
      if (result.kind === "ok") {
        const changed =
          lastDoc?.name !== result.doc.name ||
          lastDoc?.markdown !== result.doc.markdown;
        if (changed) {
          try {
            await showDocument(container, result.doc);
            lastDoc = result.doc;
          } catch {}
        }
      } else if (result.kind === "gone") {
        markGone();
      }
    } finally {
      fetching = false;
    }
    if (refetchRequested) {
      refetchRequested = false;
      await refresh();
    }
  };

  applyTheme();
  darkQuery.addEventListener("change", async () => {
    applyTheme();
    if (lastDoc && !gone) {
      try {
        await showDocument(container, lastDoc);
      } catch {}
    }
  });

  const closeEvents = () => {
    source?.close();
    source = null;
    if (reopenTimer !== null) {
      clearTimeout(reopenTimer);
      reopenTimer = null;
    }
  };

  const openEvents = () => {
    const current = new EventSource("events");
    source = current;
    current.addEventListener("open", () => void refresh());
    current.addEventListener("change", () => void refresh());
    current.addEventListener("gone", markGone);
    current.addEventListener("error", async () => {
      await refresh();
      if (
        gone ||
        source !== current ||
        reopenTimer !== null ||
        current.readyState !== EventSource.CLOSED
      ) {
        return;
      }
      reopenTimer = setTimeout(() => {
        reopenTimer = null;
        if (!gone) {
          openEvents();
        }
      }, 2000);
    });
  };

  let started = false;

  document.addEventListener("visibilitychange", () => {
    if (document.visibilityState !== "visible") {
      closeEvents();
      return;
    }
    void refresh();
    if (started && !gone && source === null && reopenTimer === null) {
      openEvents();
    }
  });

  const connect = async () => {
    try {
      await initHighlighter();
    } catch {}
    await refresh();
    started = true;
    if (gone || document.visibilityState !== "visible") {
      return;
    }
    openEvents();
  };
  void connect();
}
