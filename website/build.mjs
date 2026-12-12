import { copyFileSync, cpSync, mkdirSync, readFileSync, rmSync, writeFileSync } from "node:fs";
import { Marked } from "marked";

const guides = [
  ["/docs/recording", "Recording", "Record offline, recover a connection and find a missing transcript."],
  ["/docs/settings", "Charm Link settings", "Change the button, display and power settings or update your Stick."],
  ["/docs/dot-bridge", "Sharing transcripts", "Send text to a Dot or use the iPhone share sheet and Shortcuts."],
  ["/bridge", "Private Dot bridge", "Deploy a bridge, pair your phone and test automatic delivery."],
  ["/docs/development", "Development and releases", "Run hardware checks, sign updates and contribute animated faces."],
];

rmSync("dist", { recursive: true, force: true });
cpSync("public", "dist", { recursive: true });
mkdirSync("dist/docs");
copyFileSync("../LICENSE", "dist/license.txt");
copyFileSync("../versions.json", "dist/versions.json");
copyFileSync("../avatars/sprout.json", "dist/sprout.json");

const markdown = new Marked({
  renderer: {
    heading({ depth, text, tokens }) {
      const id = text.toLowerCase().replace(/[^a-z0-9 -]/g, "").replaceAll(" ", "-");
      return `<h${depth} id="${id}">${this.parser.parseInline(tokens)}</h${depth}>\n`;
    },
  },
  walkTokens(token) {
    if (token.type !== "link") return;
    const [path, hash] = token.href.split("#");
    if (!path || path.includes(":")) return;
    const local = {
      "../README.md": "/",
      "../self-hosted/README.md": "/bridge",
      "../versions.json": "/versions.json",
      "../avatars/sprout.json": "/sprout.json",
    };
    const page = local[path] ?? (path.endsWith(".md")
      ? "/docs/" + path.slice(0, -3)
      : "https://github.com/0libote/stick-s3-charm/" + (path.endsWith("/") ? "tree" : "blob") + "/main/" + path.slice(3));
    token.href = page + (hash ? "#" + (hash === "build-your-charm" ? "setup" : hash) : "");
  },
});

function page(path, title, content) {
  const links = [["/docs", "Overview"], ["/#setup", "Setup"], ...guides];
  const menu = links.map(([url, label]) =>
    `<a href="${url}"${url === path ? ' aria-current="page"' : ""}>${label}</a>`
  ).join("\n");
  writeFileSync(`dist${path}.html`, `<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>${title} — Stick S3 Charm</title>
  <link rel="stylesheet" href="/style.css">
</head>
<body>
  <a class="skip" href="#main">Skip to content</a>
  <header class="docs-header"><div class="wrap top">
    <a class="brand" href="/">Stick S3 Charm</a>
    <a href="/docs">Docs</a>
  </div></header>
  <div class="wrap docs">
    <nav aria-label="Documentation">${menu}</nav>
    <main class="guide" id="main">${content}</main>
  </div>
  <footer class="wrap footer"><a href="/">← Stick S3 Charm</a><a href="/license.txt">MIT license</a></footer>
</body>
</html>\n`);
}

page("/docs", "Documentation", `<h1>Documentation</h1>
  <p>New to Charm? <a href="/#setup">Start with setup</a> to install the firmware and make your first recording.</p>
  ${guides.map(([path, title, description]) =>
    `<a class="topic" href="${path}"><strong>${title} →</strong><p>${description}</p></a>`
  ).join("\n")}`);

for (const [path, title] of guides) {
  const source = path === "/bridge" ? "../self-hosted/README.md" : `..${path}.md`;
  const text = readFileSync(source, "utf8").replace("> [!IMPORTANT]\n> ", "> **Important.** ");
  page(path, title, markdown.parse(text));
}
