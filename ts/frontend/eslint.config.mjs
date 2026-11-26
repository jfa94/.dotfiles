import eslint from '@eslint/js'
import {defineConfig, globalIgnores} from 'eslint/config'
import tseslint from 'typescript-eslint'
import prettierRecommended from 'eslint-plugin-prettier/recommended'
import pluginSecurity from 'eslint-plugin-security'
import boundaries from 'eslint-plugin-boundaries'
import noRelativeImportPaths from 'eslint-plugin-no-relative-import-paths'
import globals from 'globals'

export default defineConfig(
    globalIgnores([
        'node_modules/',
        '.next/',
        'out/',
        'dist/',
        'coverage/',
        '**/*.d.ts',
        '.dependency-cruiser.*',
        '.claude/',
        '.stryker-tmp/',
    ]),

    eslint.configs.recommended,
    prettierRecommended,

    // TypeScript: strictest type-checked linting
    {
        files: ['**/*.ts', '**/*.tsx'],
        extends: [tseslint.configs.strictTypeChecked, tseslint.configs.stylisticTypeChecked],
        plugins: {
            '@typescript-eslint': tseslint.plugin,
            'no-relative-import-paths': noRelativeImportPaths,
        },
        languageOptions: {
            parser: tseslint.parser,
            parserOptions: {
                projectService: true,
                tsconfigRootDir: import.meta.dirname,
            },
            globals: {...globals.node, ...globals.browser},
        },
        rules: {
            // Type safety — zero tolerance for unsafe operations
            '@typescript-eslint/no-explicit-any': 'error',
            '@typescript-eslint/no-unsafe-assignment': 'error',
            '@typescript-eslint/no-unsafe-call': 'error',
            '@typescript-eslint/no-unsafe-member-access': 'error',
            '@typescript-eslint/no-unsafe-return': 'error',
            '@typescript-eslint/no-floating-promises': 'error',
            '@typescript-eslint/no-misused-promises': 'error',
            '@typescript-eslint/require-await': 'error',
            '@typescript-eslint/no-unnecessary-condition': 'error',
            '@typescript-eslint/strict-boolean-expressions': 'error',
            '@typescript-eslint/switch-exhaustiveness-check': 'error',
            '@typescript-eslint/no-non-null-assertion': 'error',
            '@typescript-eslint/consistent-type-imports': [
                'error',
                {
                    prefer: 'type-imports',
                    fixStyle: 'inline-type-imports',
                },
            ],

            // Naming conventions (camelCase vars, PascalCase components)
            '@typescript-eslint/naming-convention': [
                'error',
                {selector: 'default', format: ['camelCase']},
                {selector: 'variable', format: ['camelCase', 'UPPER_CASE', 'PascalCase']},
                {selector: 'parameter', format: ['camelCase'], leadingUnderscore: 'allow'},
                {selector: 'typeLike', format: ['PascalCase']},
                {selector: 'enumMember', format: ['PascalCase']},
                {selector: 'property', format: null}, // allow flexible object keys
                {
                    selector: 'function',
                    format: ['camelCase', 'PascalCase'], // PascalCase for React components
                },
                {
                    selector: 'import',
                    format: ['camelCase', 'PascalCase'], // allow both for imports
                },
            ],

            // Slash comments only (no block comments)
            'multiline-comment-style': ['error', 'separate-lines'],

            // Absolute imports only
            'no-relative-import-paths/no-relative-import-paths': [
                'error',
                {allowSameFolder: true, rootDir: 'src', prefix: '@'},
            ],

            // General quality
            'no-console': ['error', {allow: ['warn', 'error']}],
            eqeqeq: ['error', 'always'],
            curly: ['error', 'all'],
        },
    },

    // Security rules
    {
        plugins: {security: pluginSecurity},
        rules: {
            'security/detect-eval-with-expression': 'error',
            'security/detect-child-process': 'error',
            'security/detect-non-literal-fs-filename': 'warn',
            'security/detect-non-literal-require': 'warn',
            'security/detect-possible-timing-attacks': 'warn',
            'security/detect-unsafe-regex': 'error',
            'security/detect-buffer-noassert': 'error',
            'security/detect-pseudoRandomBytes': 'error',
            'security/detect-bidi-characters': 'error',
        },
    },

    // Architectural boundaries
    {
        files: ['src/**/*.ts', 'src/**/*.tsx'],
        plugins: {boundaries},
        settings: {
            // Without a resolver, `@/` imports are never classified and the rule never fires
            'import/resolver': {typescript: {alwaysTryTypes: true}},
            // One element per layer: flat files belong to it, same-layer imports are internal
            'boundaries/elements': [
                {type: 'app', pattern: 'src/app'},
                {type: 'components', pattern: 'src/components'},
                {type: 'hooks', pattern: 'src/hooks'},
                {type: 'services', pattern: 'src/services'},
                {type: 'domain', pattern: 'src/domain'},
                {type: 'lib', pattern: 'src/lib'},
                {type: 'types', pattern: 'src/types'},
                {type: 'utils', pattern: 'src/utils'},
                {type: 'config', pattern: 'src/config'},
            ],
            'boundaries/ignore': ['**/*.test.ts', '**/*.test.tsx', '**/*.spec.ts'],
        },
        rules: {
            'boundaries/dependencies': [
                2,
                {
                    default: 'disallow',
                    policies: [
                        // App layer: entry point, may import every other layer
                        {
                            from: {element: {type: 'app'}},
                            allow: {
                                to: {
                                    element: {
                                        types: [
                                            'components',
                                            'hooks',
                                            'lib',
                                            'services',
                                            'domain',
                                            'types',
                                            'utils',
                                            'config',
                                        ],
                                    },
                                },
                            },
                        },
                        // Components: NO services (use hooks or server actions instead)
                        {
                            from: {element: {type: 'components'}},
                            allow: {to: {element: {types: ['components', 'hooks', 'lib', 'domain', 'types', 'utils']}}},
                        },
                        // Hooks: client-side glue to services; never to components or app
                        {
                            from: {element: {type: 'hooks'}},
                            allow: {
                                to: {
                                    element: {
                                        types: ['hooks', 'services', 'domain', 'lib', 'types', 'utils', 'config'],
                                    },
                                },
                            },
                        },
                        // Services: orchestration layer
                        {
                            from: {element: {type: 'services'}},
                            allow: {to: {element: {types: ['domain', 'lib', 'types', 'utils', 'config']}}},
                        },
                        // Domain: pure business logic, minimal deps
                        {from: {element: {type: 'domain'}}, allow: {to: {element: {types: ['types', 'utils']}}}},
                        // Infrastructure
                        {from: {element: {type: 'lib'}}, allow: {to: {element: {types: ['types', 'utils', 'config']}}}},
                        // Leaf nodes (types imports nothing: no policy, so the default disallows)
                        {from: {element: {type: 'utils'}}, allow: {to: {element: {type: 'types'}}}},
                        {from: {element: {type: 'config'}}, allow: {to: {element: {type: 'types'}}}},
                    ],
                },
            ],
            'boundaries/no-unknown-dependencies': 'error',
        },
    },

    // Disable type-checked for JS config files
    {
        files: ['**/*.js', '**/*.mjs', '**/*.cjs'],
        extends: [tseslint.configs.disableTypeChecked],
        languageOptions: {globals: globals.node},
    }
)
