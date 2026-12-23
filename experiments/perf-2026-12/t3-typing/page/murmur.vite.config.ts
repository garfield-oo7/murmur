import react from "@vitejs/plugin-react";
import { defineConfig } from "vite-plus";
import { tailwindPlugins } from "./vite/tailwind";

const empty = Object.fromEntries(
  ["VITE_WS_URL", "VITE_HTTP_URL", "VITE_T3CODE_RELAY_URL", "VITE_CLERK_PUBLISHABLE_KEY",
    "VITE_CLERK_JWT_TEMPLATE", "VITE_CLERK_CLI_OAUTH_CLIENT_ID", "VITE_RELAY_OTLP_TRACES_URL",
    "VITE_RELAY_OTLP_TRACES_DATASET", "VITE_RELAY_OTLP_TRACES_TOKEN", "VITE_HOSTED_APP_URL",
    "VITE_HOSTED_APP_CHANNEL", "T3CODE_DESKTOP_UPDATE_REPOSITORY", "VITE_RELEASE_CHANNEL", "APP_VERSION",
  ].map((name) => [`import.meta.env.${name}`, '""']),
);

export default defineConfig({
  base: "./",
  assetsInclude: ["**/*.wasm"],
  plugins: [
    import("@generaltranslation/compiler").then(({ vite }) => vite()),
    react({ compiler: true } as any),
    tailwindPlugins(false),
  ],
  define: empty,
  resolve: { tsconfigPaths: true, dedupe: ["react", "react-dom"] },
  oxc: { target: ["chrome111"] },
  worker: { format: "es" },
  build: { outDir: process.env.MURMUR_OUT, emptyOutDir: true, sourcemap: false, rolldownOptions: { input: ["murmur.html"] } },
} as any);
