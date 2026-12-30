import assert from "node:assert/strict";
import { spawnSync } from "node:child_process";
import { mkdirSync, mkdtempSync, readFileSync, rmSync, symlinkSync, writeFileSync } from "node:fs";
import { tmpdir } from "node:os";
import { dirname, join, relative } from "node:path";
import { test } from "node:test";
import { fileURLToPath } from "node:url";

const here = import.meta.dirname;
const ESLINT = `import { rules } from "@escarcelle/lint-config/eslint";
export default await rules(import.meta.dirname);`;

/**
 * Makes a package that uses these settings and runs one tool in it.
 *
 * @param {import("node:test").TestContext} t
 * @param {Record<string, string>} files
 * @param {string[]} command
 */
function run(t, files, [tool = "", ...args]) {
  const dir = mkdtempSync(join(tmpdir(), "lint-config-"));
  t.after(() => {
    rmSync(dir, { recursive: true });
  });
  mkdirSync(join(dir, "node_modules/@escarcelle"), { recursive: true });
  symlinkSync(here, join(dir, "node_modules/@escarcelle/lint-config"));
  for (const [name, text] of Object.entries({ "package.json": "{}", ...files })) {
    mkdirSync(dirname(join(dir, name)), { recursive: true });
    writeFileSync(join(dir, name), text);
  }
  const { stdout, stderr } = spawnSync(join(here, "node_modules/.bin", tool), args, {
    cwd: dir,
    encoding: "utf8",
  });
  return { dir, stdout, output: stdout + stderr };
}

/**
 * @param {import("node:test").TestContext} t
 * @param {Record<string, string>} files
 */
function eslint(t, files) {
  const { dir, stdout, output } = run(
    t,
    { "eslint.config.js": ESLINT, "tsconfig.json": '{"include": ["src"]}', ...files },
    ["eslint", "src", "-f", "json"],
  );
  assert.match(stdout, /^\[/, output);
  /** @type {import("eslint").ESLint.LintResult[]} */
  const results = JSON.parse(stdout);
  return Object.fromEntries(
    results.map((r) => [relative(dir, r.filePath), r.messages.map((m) => m.ruleId ?? m.message)]),
  );
}

test("ESLint knows the types, is looser with tests and leaves generated files out", (t) => {
  const code = "export async function f(): Promise<void> {}\nf();\nconst x: any = 1;\nx.y();\n";
  const found = eslint(t, { "src/a.ts": code, "src/a.test.ts": code, "src/a.gen.ts": code });
  assert.deepEqual(found, {
    "src/a.ts": [
      "@typescript-eslint/no-empty-function",
      "@typescript-eslint/no-floating-promises",
      "@typescript-eslint/no-explicit-any",
      "@typescript-eslint/no-unsafe-call",
      "@typescript-eslint/no-unsafe-member-access",
    ],
    "src/a.test.ts": ["@typescript-eslint/no-empty-function"],
  });
});

const ui = {
  "package.json": '{"dependencies": {"@escarcelle/ui": "1"}}',
  "src/a.ts": "debugger;",
  "src/b.mts": "debugger;",
};

test("a package that uses ui gets ui's rules", (t) => {
  const found = eslint(t, {
    ...ui,
    "node_modules/@escarcelle/ui/package.json":
      '{"type": "module", "exports": {"./eslint": "./e.js"}}',
    "node_modules/@escarcelle/ui/e.js": `const rule = { create: (c) => ({ Program: (node) => c.report({ node, message: "no" }) }) };
      const plugin = { rules: { colour: rule } };
      export default { configs: { recommended: { plugins: { ui: plugin }, rules: { "ui/colour": "error" } } } };`,
  });
  assert.deepEqual(found, {
    "src/a.ts": ["ui/colour", "no-debugger"],
    "src/b.mts": ["ui/colour", "no-debugger"],
  });
});

test("ESLint does not go on without the rules of a ui that is not installed", (t) => {
  const { output } = run(t, { ...ui, "eslint.config.js": ESLINT }, ["eslint", "src"]);
  assert.match(output, /Cannot find module '@escarcelle\/ui\/eslint'/);
});

test("ESLint does not go on when the installed ui brings no rules", (t) => {
  const { output } = run(
    t,
    {
      ...ui,
      "eslint.config.js": ESLINT,
      "node_modules/@escarcelle/ui/package.json":
        '{"type": "module", "exports": {"./eslint": "./e.js"}}',
      "node_modules/@escarcelle/ui/e.js": "export default { configs: {} };",
    },
    ["eslint", "src"],
  );
  assert.match(output, /TypeError: Cannot destructure/);
});

test("Prettier takes the settings and leaves Markdown alone", (t) => {
  const { output } = run(
    t,
    {
      "package.json": '{\n  "prettier": "@escarcelle/lint-config/prettier"\n}\n',
      "wide.ts": `export const wide = [${'"0123456789", '.repeat(4)}"0123456789"];\n`,
      "single.ts": "export const a = 'b';\n",
      "README.md": "| a | b |\n|--|--|\n",
    },
    ["prettier", "--list-different", "."],
  );
  assert.equal(output, "single.ts\n");
});

test("Stylelint knows the variables of the package's other stylesheets", (t) => {
  const { output } = run(
    t,
    {
      "package.json": `{"stylelint": {"extends": "@escarcelle/lint-config/stylelint", "referenceFiles": "**/*.css"}}`,
      "tokens.css": ":root {\n  --ink: oklch(20% 0 0deg);\n}\n",
      "a.css": ".a {\n  color: var(--ink);\n  background: var(--paper) !important;\n}\n",
    },
    ["stylelint", "a.css", "-f", "unix"],
  );
  assert.match(output, /Unknown custom property "--paper"/);
  assert.match(output, /declaration-no-important/);
  assert.doesNotMatch(output, /--ink/);
});

test("html-validate accepts what Prettier writes", (t) => {
  const page = `<!DOCTYPE html><html lang="en"><head><title>A page</title></head><body>
    <h1>A page</h1><p style="color: red">Text<br>and <img src="a.png" alt='A "b"'></p></body></html>`;
  const settings = {
    ".htmlvalidate.json": JSON.stringify({
      extends: [fileURLToPath(import.meta.resolve("@escarcelle/lint-config/html-validate"))],
    }),
    "package.json": '{"prettier": "@escarcelle/lint-config/prettier"}',
  };
  const { stdout } = run(t, { ...settings, "a.html": page }, ["prettier", "a.html"]);
  assert.match(stdout, /<br \/>/);
  const { output } = run(t, { ...settings, "a.html": stdout }, [
    "html-validate",
    "-f",
    "json",
    "a.html",
  ]);
  /** @type {{ messages: { ruleId: string }[] }[]} */
  const results = JSON.parse(output);
  assert.deepEqual(
    results.flatMap((r) => r.messages.map((m) => m.ruleId)),
    ["no-inline-style"],
  );
});

test("the published package holds every file its exports name", () => {
  const { stdout } = spawnSync("npm", ["pack", "--dry-run", "--json"], {
    cwd: here,
    encoding: "utf8",
  });
  const [packed] = /** @type {{ files: { path: string }[] }[]} */ (JSON.parse(stdout));
  const { exports } = /** @type {{ exports: Record<string, string> }} */ (
    JSON.parse(readFileSync(join(here, "package.json"), "utf8"))
  );
  const files = packed?.files.map((f) => `./${f.path}`);
  assert.deepEqual(
    Object.values(exports).filter((f) => !files?.includes(f)),
    [],
  );
});
