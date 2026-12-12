import { cpSync, globSync, rmSync } from "node:fs";
import { gzipSync } from "node:zlib";
import { build } from "esbuild";

await build({
  entryPoints: ["js/renderer.ts"],
  bundle: true,
  outfile: "mdv/Resources/renderer.js",
  platform: "browser",
  format: "iife",
  sourcemap: true,
  target: "es2022",
});

await build({
  entryPoints: ["js/mermaid-image-entry.ts"],
  bundle: true,
  outfile: "mdv/Resources/mermaid-image.js",
  platform: "browser",
  format: "iife",
  sourcemap: true,
  target: "es2022",
});

const shareBundle = await build({
  entryPoints: ["js/share-entry.ts"],
  bundle: true,
  write: false,
  platform: "browser",
  format: "iife",
  minify: true,
  sourcemap: false,
  target: "es2022",
});
rmSync("mdv/Resources/share.js", { force: true });
writeFileSync(
  "mdv/Resources/share.js.gz",
  gzipSync(shareBundle.outputFiles[0].contents, { level: 9 }),
);

const wasmFiles = globSync("node_modules/shiki/dist/*.wasm");
for (const wasm of wasmFiles) {
  const filename = wasm.split("/").pop();
  cpSync(wasm, `mdv/Resources/${filename}`);
}

import { readFileSync, writeFileSync } from "node:fs";

const katexCss = readFileSync(
  "node_modules/katex/dist/katex.min.css",
  "utf8",
).replace(/fonts\//g, "");
writeFileSync("mdv/Resources/katex.min.css", katexCss);

const katexFonts = globSync("node_modules/katex/dist/fonts/*.woff2");
for (const font of katexFonts) {
  const filename = font.split("/").pop();
  cpSync(font, `mdv/Resources/${filename}`);
}
