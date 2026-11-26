import {configDefaults, defineConfig} from 'vitest/config'
import path from 'path'

export default defineConfig({
    // Explicit, so tests compile JSX whether tsconfig says preserve or react-jsx
    oxc: {jsx: {runtime: 'automatic'}},
    test: {
        globals: true,
        environment: 'happy-dom',
        include: ['src/**/*.test.tsx', 'src/**/*.test.ts', 'src/**/*.spec.ts'],
        exclude: [...configDefaults.exclude, '.claude/**', '.stryker-tmp/**'],
        coverage: {
            provider: 'v8',
            enabled: true,
            reporter: ['text', 'text-summary', 'json', 'json-summary', 'html'],
            reportsDirectory: './coverage',
            include: ['src/**/*.ts', 'src/**/*.tsx'],
            exclude: [
                'src/**/*.test.ts',
                'src/**/*.spec.ts',
                'src/**/*.d.ts',
                'src/**/types/**',
                'src/**/index.ts',
                'src/**/__mocks__/**',
                'src/app/**/layout.tsx',
                'src/app/**/loading.tsx',
            ],
            thresholds: {
                lines: 80,
                functions: 80,
                branches: 75,
                statements: 80,
                perFile: true,
            },
            reportOnFailure: true,
        },
        isolate: true,
        testTimeout: 10000,
        hookTimeout: 10000,
    },
    resolve: {
        alias: {'@': path.resolve(import.meta.dirname, './src')},
    },
})
