# TypeScript scaffold reference

`ts/configure.sh` copies lint, format, test and dependency-rule configuration into a JS/TS
project. Dependency pins and the conflict policy are in the
[setup reference](setup.md#idempotency-and-conflicts).

## Usage

```sh
ts/configure.sh <frontend|node> [target-project-directory]
```

| Argument / variable        | Meaning                                                                                         |
| -------------------------- | ----------------------------------------------------------------------------------------------- |
| `frontend` \| `node`       | Config bucket: `ts/frontend/` or `ts/node/`                                                     |
| `target-project-directory` | Project to configure. Defaults to the current directory; refused when that is `ts/` itself      |
| `CONFIGURE_MODE`           | `replace`, `skip` or `prompt`; skips the interactive conflict prompt                            |
| `-h`, `--help`             | Print help and exit 0                                                                           |

Prerequisites: `node` (package.json handling) and `pnpm` (dev-dependency install, needs network).

## Copied files

| Target file               | Source                         |
| ------------------------- | ------------------------------ |
| `.prettierrc.json`        | `ts/<stack>/.prettierrc.json`        |
| `.prettierignore`         | `ts/<stack>/.prettierignore`         |
| `.stryker.config.json`    | `ts/<stack>/.stryker.config.json`    |
| `.dependency-cruiser.cjs` | `ts/<stack>/.dependency-cruiser.cjs` |
| `eslint.config.mjs`       | `ts/<stack>/eslint.config.mjs`       |
| `tsconfig.json`           | `ts/<stack>/tsconfig.json`           |
| `vitest.config.ts`        | `ts/<stack>/vitest.config.ts`        |
| `.gitignore`              | `ts/gitignore` (both stacks)   |

`ts/gitignore` is not named `.gitignore` so it does not apply inside the dotfiles repository.

## package.json

- **No package.json**: one is created with the directory name, `version` `0.0.0`, `private: true`,
  `type: "module"`, `packageManager` set to the installed pnpm version, and the scaffold scripts.
  No `engines` field is written.
- **Existing package.json**: only `scripts` are merged. `skip` keeps existing entries;
  `replace` and `prompt` let the scaffold win and report overwritten keys. No backup is made.
- The file is written with 4-space indentation.
- Dev dependencies listed in `package.scaffold.json` (`scaffoldDevDependencies`) are installed
  with `pnpm add -D`.

Scripts added by both stacks: `typecheck`, `lint`, `lint:fix`, `format`, `format:check`, `test`,
`test:watch`, `test:coverage`, `test:mutation`, `test:mutation:full`, `deps:validate`,
`deps:graph`, `audit`, `quality`.

## Smoke test and exit status

| Condition                          | Summary line                     | Exit |
| ---------------------------------- | -------------------------------- | ---- |
| Target has `src/`, checks pass     | `Smoke test: ok`                 | 0    |
| Target has `src/`, a check fails   | `Smoke test: FAILED (...)`       | 1    |
| Target has no `src/`               | `Smoke test: skipped (no src/)`  | 0    |

The smoke test runs `pnpm typecheck` then `pnpm lint` in the target.

## Frontend layer boundaries

The frontend ESLint config applies `eslint-plugin-boundaries` (v7 `policies` syntax) to
`src/**/*.ts` and `src/**/*.tsx`, excluding `*.test.ts`, `*.test.tsx` and `*.spec.ts`. Each layer
is one element whose pattern is the directory itself (`src/<layer>`), so imports within a layer are
internal. The default is `disallow`; `boundaries/no-unknown-dependencies` is an error.

It sets `import/resolver` to the TypeScript resolver (`eslint-import-resolver-typescript`,
installed by the frontend scaffold). Without it, `@/` imports (mapped to `src/` in
`tsconfig.json`) are not classified and the boundary rule does not fire.

| From         | May import                                                               |
| ------------ | ------------------------------------------------------------------------ |
| `app`        | `components`, `hooks`, `lib`, `services`, `domain`, `types`, `utils`, `config` |
| `components` | `components`, `hooks`, `lib`, `domain`, `types`, `utils`                 |
| `hooks`      | `hooks`, `services`, `domain`, `lib`, `types`, `utils`, `config`         |
| `services`   | `domain`, `lib`, `types`, `utils`, `config`                              |
| `domain`     | `types`, `utils`                                                         |
| `lib`        | `types`, `utils`, `config`                                               |
| `utils`      | `types`                                                                  |
| `config`     | `types`                                                                  |
| `types`      | nothing                                                                  |

Relative imports outside the same folder are errors; use the `@/` prefix.

## Dependency-cruiser rules

| Rule                        | Stacks   | Forbids                                                              |
| --------------------------- | -------- | -------------------------------------------------------------------- |
| `no-circular`               | both     | Circular dependencies                                                |
| `not-to-test`               | both     | Non-test files importing `*.test.*` / `*.spec.*` files               |
| `not-to-dev-dep`            | both     | Non-test `src/` files importing dev dependencies                     |
| `no-unresolvable`           | both     | Imports that cannot be resolved                                      |
| `domain-no-infrastructure`  | frontend | `src/domain` importing `src/services`, `lib`, `app` or `components`  |
| `components-no-services`    | frontend | `src/components` importing `src/services`                            |

Both stacks use a content-based dependency-cruiser cache.
