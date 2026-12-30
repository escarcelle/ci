import { readFileSync } from "node:fs";
import { createRequire } from "node:module";
import { join } from "node:path";
import { pathToFileURL } from "node:url";

import js from "@eslint/js";
import tseslint from "typescript-eslint";

const UI = "@escarcelle/ui";

const GLOBALS =
  "window document navigator console fetch URL URLSearchParams setTimeout clearTimeout setInterval clearInterval " +
  "requestAnimationFrame cancelAnimationFrame queueMicrotask WebSocket EventSource AbortController Headers Request " +
  "Response FormData Blob File FileReader IntersectionObserver MutationObserver ResizeObserver CustomEvent Event " +
  "EventTarget TextEncoder TextDecoder crypto btoa atob " +
  // service workers
  "self ServiceWorkerGlobalScope clients " +
  // Vitest
  "describe it test expect beforeAll beforeEach afterAll afterEach vi";

/** Turns off the rules that need types, for files no tsconfig.json names. */
export const untyped = tseslint.configs.disableTypeChecked;

/**
 * The rules for one package. A package that uses `@escarcelle/ui` gets ui's own
 * rules too, from the version it uses.
 *
 * @param {string} dir the folder of its package.json, `import.meta.dirname` in its eslint.config.js
 * @returns {Promise<import("eslint").Linter.Config[]>}
 */
export async function rules(dir) {
  return [
    {
      ignores: [
        "**/static/**",
        "**/dist/**",
        "**/build/**",
        "**/.cache/**",
        "**/coverage/**",
        "**/*.min.*",
        "**/*.gen.ts",
        "**/*.gen.js",
        "**/test-stubs/**",
        "**/__mocks__/**",
        "**/fixtures/**",
      ],
    },
    js.configs.recommended,
    ...tseslint.configs.strictTypeChecked,
    ...tseslint.configs.stylisticTypeChecked,
    {
      languageOptions: {
        parserOptions: { projectService: true, tsconfigRootDir: dir },
        globals: Object.fromEntries(GLOBALS.split(" ").map((name) => [name, "readonly"])),
      },
      rules: {
        "@typescript-eslint/no-unused-vars": [
          "error",
          {
            argsIgnorePattern: "^_",
            varsIgnorePattern: "^_",
            caughtErrorsIgnorePattern: "^_",
            destructuredArrayIgnorePattern: "^_",
            ignoreRestSiblings: true,
          },
        ],
        "@typescript-eslint/consistent-type-imports": [
          "error",
          { prefer: "type-imports", fixStyle: "inline-type-imports" },
        ],
        "@typescript-eslint/no-explicit-any": "error",
        "@typescript-eslint/no-misused-promises": [
          "error",
          { checksVoidReturn: { attributes: false } },
        ],
        "@typescript-eslint/restrict-template-expressions": [
          "error",
          { allowNumber: true, allowBoolean: true, allowNullish: false },
        ],
        "@typescript-eslint/switch-exhaustiveness-check": [
          "error",
          { considerDefaultExhaustiveForUnions: true },
        ],
        "no-console": ["warn", { allow: ["warn", "error"] }],
        eqeqeq: ["error", "always", { null: "ignore" }],
        curly: ["error", "all"],
        "no-var": "error",
        "prefer-const": "error",
        "no-throw-literal": "error",
      },
    },
    {
      files: ["**/*.test.{ts,js}", "**/test-helpers/**"],
      rules: {
        "@typescript-eslint/no-non-null-assertion": "off",
        "@typescript-eslint/no-explicit-any": "off",
        "@typescript-eslint/no-unsafe-assignment": "off",
        "@typescript-eslint/no-unsafe-member-access": "off",
        "@typescript-eslint/no-unsafe-call": "off",
        "@typescript-eslint/no-unsafe-argument": "off",
        "@typescript-eslint/no-unsafe-return": "off",
        "@typescript-eslint/no-extraneous-class": "off",
        "@typescript-eslint/no-unnecessary-condition": "off",
        "@typescript-eslint/no-misused-spread": "off",
        "@typescript-eslint/unbound-method": "off",
        "@typescript-eslint/require-await": "off",
        "no-console": "off",
      },
    },
    {
      files: ["**/wire/*.ts", "*.config.ts", "*.config.js", "*.mjs", "**/*.test.{ts,js}"],
      ...untyped,
    },
    ...(await design(dir)),
  ];
}

/**
 * @param {string} dir
 * @returns {Promise<import("eslint").Linter.Config[]>}
 */
async function design(dir) {
  const own = createRequire(join(dir, "package.json"));
  const manifest = /** @type {Partial<Record<string, Record<string, string>>>} */ (
    JSON.parse(readFileSync(join(dir, "package.json"), "utf8"))
  );
  if (
    !["dependencies", "devDependencies", "peerDependencies"].some((k) => UI in (manifest[k] ?? {}))
  ) {
    return [];
  }
  const { default: plugin } =
    /** @type {{ default: { configs: { recommended: import("eslint").Linter.Config } } }} */ (
      await import(pathToFileURL(own.resolve(`${UI}/eslint`)).href)
    );
  const { ...recommended } = plugin.configs.recommended; // fails when ui brings none
  return [{ ...recommended, name: "escarcelle/ui-recommended", files: ["**/*.{ts,tsx,mts,cts}"] }];
}
