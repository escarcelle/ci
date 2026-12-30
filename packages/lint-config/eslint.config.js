import { rules } from "@escarcelle/lint-config/eslint";

export default [
  ...(await rules(import.meta.dirname)),
  // The rule does not see a cast written as a comment.
  { rules: { "@typescript-eslint/no-unsafe-assignment": "off" } },
];
