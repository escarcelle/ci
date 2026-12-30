# @escarcelle/lint-config

Settings for [ESLint](https://eslint.org), [Prettier](https://prettier.io), [Stylelint](https://stylelint.io) and [html-validate](https://html-validate.org) that the packages of [escarcelle](https://github.com/escarcelle) share.

```sh
npm install --save-dev @escarcelle/lint-config eslint prettier
```

A package with stylesheets also installs `stylelint` and `stylelint-config-standard`, one with HTML pages `html-validate`. ESLint needs TypeScript up to version 6 under the name `typescript`, because typescript-eslint cannot use version 7 yet.

## Use

ESLint, in `eslint.config.js`:

```js
import { rules } from "@escarcelle/lint-config/eslint";

export default await rules(import.meta.dirname);
```

The rules use the types of your code, so every file must belong to a `tsconfig.json`. Tests, `*.mjs` and `*.config.js` beside the `package.json` do not need one. `untyped`, from the same module, turns these rules off for more files:

```js
export default [
  ...(await rules(import.meta.dirname)),
  { files: ["scripts/*.ts"], ...untyped },
];
```

If the package uses `@escarcelle/ui`, ui's own rules are added, from the version that is installed.

Prettier and Stylelint, in `package.json`:

```json
{
  "prettier": "@escarcelle/lint-config/prettier",
  "stylelint": {
    "extends": "@escarcelle/lint-config/stylelint",
    "referenceFiles": "**/*.css"
  }
}
```

`referenceFiles` names the stylesheets that define your custom properties. Prettier changes a Markdown file only when it begins with `<!-- @format -->`.

html-validate, in `.htmlvalidate.json`:

```json
{
  "extends": ["@escarcelle/lint-config/html-validate"]
}
```

## License

Apache-2.0. See [LICENSE](LICENSE).
