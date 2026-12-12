// ============================================================
// next.config.ts — Next.js settings for the web service.
//
// This file is read once during `next build` and baked into the
// build output, so it must not depend on per-environment values
// like AUTH_URL / TODO_URL / AGENT_URL. The /api forwarding (to auth,
// todo or the agent) lives in proxy.ts, which reads them at runtime.
// ============================================================

import type { NextConfig } from "next";

const nextConfig: NextConfig = {
  // `next build` also writes .next/standalone: a minimal server.js
  // plus only the node_modules files it needs. The Docker image
  // copies just that folder, so it stays small (see Dockerfile).
  output: "standalone",

  experimental: {
    // How long the forwarding in proxy.ts waits for a backend service
    // to answer, in milliseconds. The default is 30 s; then Next.js
    // cuts the connection and the user sees "Cannot reach the agent",
    // even though the agent is still working. One chat message can
    // take several LLM calls (orchestrator + todo agent), so 30 s is
    // too short for slower models. 120 s gives them room.
    proxyTimeout: 120_000,
  },

  cacheComponents: true,
  partialPrefetching: true,
  turbopack: {
    rules: {
      "*.css": {
        loaders: ["@tailwindcss/turbopack"],
        as: "*.css",
      },
    },
  },
};

export default nextConfig;
