import { defineConfig } from 'vitest/config'

export default defineConfig({
  test: {
    globals: true,
    environment: 'node',
    setupFiles: ['./tests/setup.ts'],
    include: ['tests/**/*.test.ts'],
    exclude: [],  // Allow WIP tests during development
    // Nearly all the time goes to the shell processes the tests start, so run
    // the files side by side. Each test already starts a fresh shell.
    pool: 'forks',
    fileParallelism: true,
    coverage: {
      provider: 'v8',
      reporter: ['text', 'json', 'html'],
      exclude: [
        'tests/**',
        '.claude/**',
        'node_modules/**',
        '**/*.config.ts'
      ]
    }
  }
})
