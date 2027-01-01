import { describe, it, expect } from 'vitest'
import { isShellAvailable, runInShell } from '../helpers'

/** Runs wrap_text with the given arguments, as shell words, on a terminal this wide. */
const wrap = (shell: 'bash' | 'zsh', columns: number, args: string) => {
  const result = runInShell(shell, `source ./utils/text.sh; COLUMNS=${columns}; wrap_text ${args}`)
  expect(result.code).toBe(0)
  return result.stdout.replace(/\n$/, '').split('\n')
}

describe.each(['bash', 'zsh'] as const)('wrap_text() in %s', (shell) => {
  describe.skipIf(!isShellAvailable(shell))('wrapping', () => {
    it.each([
      ['wraps to the terminal', 20, '"This is a very long line of text"', ['This is a very long', 'line of text']],
      ['wraps to a narrower maximum', 80, '--max 10 "one two three"', ['one two', 'three']],
      ['does not exceed the terminal for a wider maximum', 10, '--max 80 "one two three"', ['one two', 'three']],
      ['keeps text that fits as it is', 80, '"a  b   c"', ['a  b   c']],
      ['keeps newlines, blank lines and indentation', 80, `$'a\\n\\n  b'`, ['a', '', '  b']],
      ['breaks at tabs', 15, `$'word1\\tword2\\tword3'`, ['word1\tword2', 'word3']],
      ['breaks after semicolons', 20, '"one;two;three;four;five;six;;seven"', ['one;two;three;four;', 'five;six;;seven']],
      ['moves a word of 10 characters whole', 15, '"one two abcdefghij;"', ['one two', 'abcdefghij;']],
      ['splits a longer word after 8 characters', 20, '"a word internationalization"', ['a word internat-', 'ionalization']],
      ['moves a longer word when 8 characters do not fit', 20, '"abcdefghijklmn abcdefghijk"', ['abcdefghijklmn', 'abcdefghijk']],
      ['fills lines with a word wider than them', 10, '"abcdefghijklmnopqrstuvwxyz"', ['abcdefghi-', 'jklmnopqr-', 'stuvwxyz']],
      ['can keep words whole', 20, '--keep-words "run ~/.ssh/a-very-long-file-name now"', ['run', '~/.ssh/a-very-long-file-name', 'now']],
      ['counts prefixes', 12, '--first "✓ " --next "    " "alpha beta x"', ['✓ alpha beta', '    x']],
      ['counts characters, not bytes', 10, '"éééé ✓✓✓✓✓ x"', ['éééé ✓✓✓✓✓', 'x']],
      ['keeps backslashes', 80, `'back\\nslash \\d'`, ['back\\nslash \\d']]
    ])('%s', (_, columns, args, expected) => {
      expect(wrap(shell, columns, args)).toEqual(expected)
    })

    it('gives colors, links and tags no width and keeps them whole', () => {
      expect(wrap(shell, 8, `$'\\e[1;31mred\\e[0m {{BOLD}}text{{RESET}} end'`))
        .toEqual(['\x1b[1;31mred\x1b[0m {{BOLD}}text{{RESET}}', 'end'])
      expect(wrap(shell, 9, `$'\\e]8;;https://a.b/c d;e\\alink\\e]8;;\\a \\e]8;;https://a.b\\e\\\\two\\e]8;;\\e\\\\ x'`))
        .toEqual(['\x1b]8;;https://a.b/c d;e\x07link\x1b]8;;\x07 \x1b]8;;https://a.b\x1b\\two\x1b]8;;\x1b\\', 'x'])
    })

    it('splits a colored word by its visible characters', () => {
      expect(wrap(shell, 20, `$'a word \\e[1minternationalization\\e[0m'`))
        .toEqual(['a word \x1b[1minternat-', 'ionalization\x1b[0m'])
    })

    it('rejects a maximum that is not a positive number', () => {
      expect(runInShell(shell, 'source ./utils/text.sh; wrap_text --max 0 x').code).toBe(2)
    })

    it('reads the terminal width from COLUMNS', () => {
      expect(runInShell(shell, 'source ./utils/text.sh; COLUMNS=123; terminal_columns').stdout.trim()).toBe('123')
      expect(runInShell(shell, 'source ./utils/text.sh; COLUMNS=; terminal_columns').stdout.trim()).toMatch(/^[1-9]\d*$/)
    })
  })
})
