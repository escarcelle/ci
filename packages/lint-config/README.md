# @escarcelle/lint-config

Settings for [ESLint](https://eslint.org), [Prettier](https://prettier.io), [Stylelint](https://stylelint.io) and [html-validate](https://html-validate.org) that the packages of [escarcelle](https://github.com/escarcelle) share.

It is not on npm yet. Until then, run `npm pack ./packages/lint-config` in a clone of this repository, and install the file it makes in place of the name `@escarcelle/lint-config` below.

## Install

You need Node.js 24.15 or newer.

```sh
npm install --save-dev @escarcelle/lint-config eslint@10 prettier@3 typescript@6
```

A package with stylesheets also needs `stylelint@18` and `stylelint-config-standard@41`, one with HTML pages `html-validate@11`. ESLint reads your types with TypeScript 6, because [typescript-eslint](https://typescript-eslint.io) cannot use version 7 yet. A package that compiles with version 7 installs version 6 beside it, as `typescript@npm:@typescript/typescript6@6`, which has no command `tsc`.

## ESLint

In `eslint.config.mjs`, beside the `package.json`:

```js
import { rules } from "@escarcelle/lint-config/eslint";

export default await rules(import.meta.dirname);
```

Then `npx eslint .` checks the package.

The rules use the types of your code, so each file must belong to a `tsconfig.json`. These files do not need one: tests (`*.test.ts` and `*.test.js`), `*.ts` in a folder `wire`, and `*.mjs`, `*.config.ts` and `*.config.js` beside the `package.json`. For more files, turn these rules off with `untyped`:

```js
import { rules, untyped } from "@escarcelle/lint-config/eslint";

export default [
  ...(await rules(import.meta.dirname)),
  { files: ["scripts/*.ts"], ...untyped },
];
```

If the `package.json` lists `@escarcelle/ui`, the rules of ui are added, from the version that is installed. They are the block named `escarcelle/ui-recommended`, so a package they do not fit can filter it out by that name.

## Prettier and Stylelint

In `package.json`:

```json
{
  "prettier": "@escarcelle/lint-config/prettier",
  "stylelint": {
    "extends": "@escarcelle/lint-config/stylelint",
    "referenceFiles": ["src/**/*.css"]
  }
}
```

`referenceFiles` names the stylesheets that define your custom properties. A variable that none of them defines is an error. If you use `@escarcelle/ui`, add `node_modules/@escarcelle/ui/css/system.css`. Each entry must match a file. Prettier changes a `*.md` file only if it begins with `<!-- @format -->` or `<!-- @prettier -->`.

## html-validate

In `.htmlvalidate.json`:

```json
{
  "extends": ["@escarcelle/lint-config/html-validate"]
}
```

## License

Apache-2.0. See [LICENSE](LICENSE).
