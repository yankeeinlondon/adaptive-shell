import { statSync } from 'node:fs'
import { defineConfig } from 'vitest/config'
import { BaseSequencer, type TestSpecification } from 'vitest/node'

/**
 * Shares test files between `--shard` machines by size, largest first, so no
 * machine gets several of the slow files. Vitest itself only evens out the
 * number of files.
 */
class SizeSequencer extends BaseSequencer {
  async shard(files: TestSpecification[]): Promise<TestSpecification[]> {
    const { index, count } = this.ctx.config.shard!
    const shards = Array.from({ length: count }, () => ({ size: 0, files: [] as TestSpecification[] }))
    const sized = files
      .map(file => ({ file, size: statSync(file.moduleId).size }))
      .sort((a, b) => b.size - a.size || (a.file.moduleId < b.file.moduleId ? -1 : 1))
    for (const { file, size } of sized) {
      const lightest = shards.reduce((least, shard) => shard.size < least.size ? shard : least)
      lightest.files.push(file)
      lightest.size += size
    }
    return shards[index - 1].files
  }
}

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
    sequence: { sequencer: SizeSequencer },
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
