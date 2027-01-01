import { join } from "node:path";
import { defineConfig } from "vite";
import react from "@vitejs/plugin-react";

// Built by Bazel (//frontend/react:build) into dist/, which the workflow
// uploads as the `static` artifact: the platform serves it at "/" from the
// environment's public bucket. The core is a wasm build of core/ with
// wasm-bindgen's glue, copied into src/wasm/ (//frontend/react:wasm); the
// app imports the .wasm as an asset URL, so Vite emits it content-hashed
// under dist/assets/ and the glue fetches it from there.
//
// In production /api/ goes to the app and /.ory/ to Kratos through the
// HTTPRoute; the dev server proxies both to an app and a Kratos running
// locally. Vitest reads the `test` block (//frontend/react:test): Node, the
// seams' unit tests and the end-to-end test over the wasm ModelServer.

// The page's policy (index.html) is what the built site runs under. The
// dev server cannot: Vite's React preamble is an inline script, its styles
// are <style> elements and its reload is a WebSocket. For `serve` only,
// those three are admitted; the build leaves the policy as written.
function devServerPolicy() {
  return {
    name: "deappje:dev-server-policy",
    apply: "serve",
    transformIndexHtml: (html) =>
      html.replace(/(http-equiv="Content-Security-Policy"\s+content=")([^"]*)"/, (_, head, policy) => {
        const relaxed = policy
          .replace("script-src 'self'", "script-src 'self' 'unsafe-inline'")
          .replace("style-src 'self'", "style-src 'self' 'unsafe-inline'")
          .replace("connect-src 'self'", "connect-src 'self' ws: wss:");
        return `${head}${relaxed}"`;
      }),
  };
}

export default defineConfig({
  plugins: [react(), devServerPolicy()],
  // Bazel's sandbox is read-only but for the test's temporary directory.
  cacheDir: process.env.TEST_TMPDIR ? join(process.env.TEST_TMPDIR, "vite") : "node_modules/.vite",
  server: {
    proxy: {
      "/api": "http://localhost:8080",
      "/.ory": "http://localhost:4433",
    },
  },
  test: {
    environment: "node",
    include: ["src/**/*.test.{ts,tsx}"],
    watch: false,
    // A scenario is a whole story over the wasm core, and the machine that
    // runs it is shared: vitest's five seconds are for a unit test on an
    // idle one. Bazel's own timeout bounds the run.
    testTimeout: 120_000,
    hookTimeout: 120_000,
  },
});
