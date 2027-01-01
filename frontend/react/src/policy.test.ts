import { readdir, readFile } from "node:fs/promises";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { describe, expect, it } from "vitest";

// The page's Content-Security-Policy (index.html; README.md, "The page's
// policy"): what it is, that the page as it ships carries it before
// anything it governs, and that nothing in that page needs more than it
// allows. Whether the app runs under it is looked at in a browser; this
// keeps a later change of the policy, the page or the build deliberate.

const root = join(dirname(fileURLToPath(import.meta.url)), "..");

/** The policy of a page: its directives by name, from the one meta element that carries it. */
function policyOf(html: string): Map<string, string[]> {
  const metas = [...html.matchAll(/<meta\s+http-equiv="Content-Security-Policy"\s+content="([^"]*)"\s*\/?>/g)];
  expect(metas, "one Content-Security-Policy meta element").toHaveLength(1);
  return new Map(
    metas[0][1]
      .split(";")
      .map((directive) => directive.trim().split(/\s+/))
      .filter((words) => words[0] !== "")
      .map(([name, ...sources]) => [name, sources]),
  );
}

/** The page without its comments: what a browser acts on. */
const acted = (html: string) => html.replace(/<!--[\s\S]*?-->/g, "");

const POLICY = new Map([
  // Nothing that is not named below: no frame, no plugin, no font, no media, no worker, no manifest.
  ["default-src", ["'none'"]],
  // The app's own script files, and the core, which is WebAssembly. No inline script, no eval.
  ["script-src", ["'self'", "'wasm-unsafe-eval'"]],
  // The app's own stylesheet. No inline style.
  ["style-src", ["'self'"]],
  // Thumbnails and avatars travel inside their objects and are shown from data: URLs; a decrypted file is a blob:.
  ["img-src", ["'self'", "data:", "blob:"]],
  // The API and Kratos on this origin, and the two environments' private buckets, where presigned uploads and downloads go.
  ["connect-src", ["'self'", "https://abandon-above-toss.private.s3.basable.dev", "https://abandon-above-toss.private.s3.basable.live"]],
  // No <base> moves the page's relative addresses.
  ["base-uri", ["'none'"]],
]);

describe("the page's Content-Security-Policy", () => {
  it("is the one written down, with nothing unsafe and no host but this origin and the environments' private buckets", async () => {
    const policy = policyOf(await readFile(join(root, "index.html"), "utf8"));
    expect([...policy]).toEqual([...POLICY]);
    const sources = [...policy.values()].flat();
    for (const never of ["'unsafe-inline'", "'unsafe-eval'", "'unsafe-hashes'", "*", "https:", "http:", "ws:", "wss:"]) expect(sources).not.toContain(never);
    // A host is named whole, over https: no wildcard label that another tenant's bucket would match.
    const hosts = sources.filter((source) => !source.startsWith("'") && !source.endsWith(":"));
    for (const host of hosts) expect(host).toMatch(/^https:\/\/abandon-above-toss\.private\.s3\.basable\.(dev|live)$/);
    // Directives a meta element cannot carry are the platform's headers, not written here to be ignored.
    for (const header of ["frame-ancestors", "report-uri", "report-to", "sandbox"]) expect(policy.has(header)).toBe(false);
    // Not there on purpose: Kratos answers the sign-in form with a redirect to the provider, which Chrome holds to form-action.
    expect(policy.has("form-action")).toBe(false);
  });

  it("is in the page as it ships, before anything it governs, and that page has nothing inline and nothing from elsewhere", async () => {
    const source = await readFile(join(root, "index.html"), "utf8");
    const built = await readFile(join(root, "dist", "index.html"), "utf8");
    for (const html of [source, built]) {
      const page = acted(html);
      expect([...policyOf(page)]).toEqual([...POLICY]);
      // A policy in a meta element governs what comes after it.
      const at = page.indexOf('http-equiv="Content-Security-Policy"');
      for (const governed of ["<script", "<link", "<style", "<img", "<base"]) {
        const first = page.indexOf(governed);
        if (first !== -1) expect(first, `${governed} after the policy`).toBeGreaterThan(at);
      }
      // Nothing inline: every script names a file, and no element carries a style or a handler.
      for (const [tag] of page.matchAll(/<script\b[^>]*>/g)) expect(tag).toMatch(/\ssrc="\/[^"/][^"]*"/);
      expect(page).not.toMatch(/<style\b/);
      expect(page).not.toMatch(/\sstyle=/);
      expect(page).not.toMatch(/\son[a-z]+=/);
      expect(page).not.toMatch(/<base\b/);
      // Nothing from elsewhere: every address in the page is a path on this origin.
      for (const [, address] of page.matchAll(/\s(?:src|href)="([^"]*)"/g)) expect(address).toMatch(/^\/[^/]/);
    }
    // The built page loads the app's script and its stylesheet from the site's own assets, and the core is one of them.
    expect(acted(built)).toMatch(/<script type="module" crossorigin src="\/assets\/index-[\w-]+\.js"><\/script>/);
    expect(acted(built)).toMatch(/<link rel="stylesheet" crossorigin href="\/assets\/index-[\w-]+\.css">/);
    const assets = await readdir(join(root, "dist", "assets"));
    expect(assets.filter((name) => name.endsWith(".wasm"))).toHaveLength(1);
    // What the script does that a policy would have to allow: none of it is in the bundle.
    const script = await readFile(join(root, "dist", "assets", assets.find((name) => name.endsWith(".js"))!), "utf8");
    expect(script).not.toMatch(/\beval\(/);
    expect(script).not.toMatch(/new Function\(/);
    expect(assets.filter((name) => name.endsWith(".js"))).toHaveLength(1);
  });
});
