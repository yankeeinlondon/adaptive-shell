import { afterAll, beforeAll, describe, expect, it } from 'vitest'
import { chmodSync, mkdirSync, readFileSync, readdirSync, rmSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { isShellAvailable, makeTestDir, runInShell } from '../helpers'

type Shell = 'bash' | 'zsh'
const shells = (['bash', 'zsh'] as const).filter(shell => isShellAvailable(shell))

/** Each fake tool logs its arguments to $CALLS */
const TOOLS: Record<string, string> = {
  // Prints the script of the shell it is asked for
  uv: `case "$2" in
  zsh) printf '#compdef uv\\n# a comment\\n_uv() { echo "UV: $*"; }\\n_uv "$@"\\n' ;;
  bash) echo '_uv() { COMPREPLY=(pip); }; complete -F _uv uv' ;;
esac`,
  // Too old for the option
  rg: `[ "$1" = --help ] || { echo "error"; exit 2; }
echo 'Options:'; echo '  -i, --ignore-case  Ignore case'`,
  gh: `case "$1" in
  completion) echo '_gh() { _get_comp_words_by_ref cur; }; complete -F _gh gh' ;;
  *) printf 'CORE COMMANDS\\n  auth:   Log in\\n  pr:     Manage pull requests\\n' ;;
esac`,
  claude: `case "$*" in
  --help) cat "$HELP" ;;
  'mcp --help') printf 'Commands:\\n  add <name>   Add a server\\n  list         List servers\\n' ;;
esac`,
  // Go's flag package prints help to stderr
  agy: `printf 'Usage of agy:\\n  --model   Model to use\\n\\nAvailable subcommands:\\n  login     Sign in\\n' >&2`
}

const CLAUDE_HELP = `Usage: claude [options] [command]

Options:
  --add-dir <directories...>   More directories
                               --not-an-option, as wrapped text
  --allowedTools, --allowed-tools <tools...>
      Tools to allow
  -p, --print                  Print and exit
  --[no-]color                 Use colors

Commands:
  mcp                          Manage servers
  plugin|plugins               Manage plugins
                               and more of the description
  update, upgrade [options]    Update
`

describe('completions.sh', () => {
  let dir: string

  beforeAll(() => {
    dir = makeTestDir('completions')
    mkdirSync(join(dir, 'bin'))
    writeFileSync(join(dir, 'help'), CLAUDE_HELP)
    for (const [name, body] of Object.entries(TOOLS)) {
      const file = join(dir, 'bin', name)
      writeFileSync(file, `#!/bin/sh\necho "${name} $*" >> "$CALLS"\n${body}\n`)
      chmodSync(file, 0o755)
    }
  })

  afterAll(() => rmSync(dir, { recursive: true, force: true }))

  function run(shell: Shell, script: string) {
    const result = runInShell(shell, `
dir="$(cd '${dir}' && pwd)"
export PATH="$dir/bin:$PATH" CALLS="$dir/calls.$$" HELP="$dir/help" ADAPTIVE_SHELL="$PWD"
: > "$CALLS"
source ./utils/detection.sh
source ./utils/completions.sh
items() { printf '%s\\n' "$_ADAPTIVE_HELP" | cut -f1,2 | tr '\\t\\n' ': ' | sed 's, $,,'; echo; }
${script}`, { timeout: 15000 })
    expect(result.stderr).toBe('')
    return result.stdout.trimEnd()
  }

  it('has one zsh stub for each tool', () => {
    const tools = run('bash', 'printf "%s\\n" "${ADAPTIVE_COMPLETION_TOOLS[@]}"').split('\n')
    expect(readdirSync('completions/zsh').sort()).toEqual(tools.map(tool => `_${tool}`).sort())
    for (const tool of tools) {
      expect(readFileSync(`completions/zsh/_${tool}`, 'utf8'))
        .toBe(`#compdef ${tool}\n_adaptive_complete_zsh ${tool} "$@"\n`)
    }
  })

  describe.each(shells)('%s', shell => {
    it('reads commands, aliases and options from help', () => {
      expect(run(shell, '_completion_read_level claude; items')).toBe(
        'o:--add-dir o:--allowedTools o:--allowed-tools o:-p o:--print o:--color '
        + 'c:mcp c:plugin c:plugins c:update c:upgrade'
      )
    })

    it('takes a description from the next line', () => {
      expect(run(shell, '_completion_read_level claude; printf "%s\\n" "$_ADAPTIVE_HELP" | grep allowed-tools'))
        .toBe('o\t--allowed-tools\tTools to allow')
    })

    it('follows listed subcommands and never runs other words', () => {
      expect(run(shell, '_completion_read_level claude --print "fix it" typo mcp; items; cat "$CALLS"')).toBe(
        'c:add c:list\nclaude --help\nclaude mcp --help'
      )
    })

    it('keeps the help between Tabs, but not in another directory', () => {
      expect(run(shell, `
_completion_read_help claude; _completion_read_help claude; wc -l < "$CALLS" | tr -d ' '
cd "$dir"; _completion_read_help claude; wc -l < "$CALLS" | tr -d ' '
_ADAPTIVE_HELP_TIME=$((SECONDS - 31)); _completion_read_help claude; wc -l < "$CALLS" | tr -d ' '`)).toBe('1\n2\n3')
    })

    it('reads help from stderr', () => {
      expect(run(shell, '_completion_read_level agy; items')).toBe('o:--model c:login')
    })

    it('reads commands under other headings', () => {
      expect(run(shell, `_ADAPTIVE_HELP="$(printf '%s\\n' 'Usage:' '  rex [command] [flags]' '' 'Common commands:' \
  '  ls, list      List sessions' '' 'Server:' '  server        Manage' '' 'Examples:' '  rex new' \
  '' 'Flags:' '  -h, --help   Help' | _completion_parse_help rex)"; items`))
        .toBe('c:ls c:list c:server o:-h o:--help')
    })

    it('rejects output that is not a completion script', () => {
      expect(run(shell, `completion_script ${shell} rg || echo rejected; completion_script ${shell} jq || echo none`))
        .toBe('rejected\nnone')
    })

    it('removes the files that adaptive.sh used to write, and only those', () => {
      expect(run(shell, `
HOME="$dir/home.$$"; mkdir -p "$HOME/.completions"
touch "$HOME/.completions/_uv" "$HOME/.completions/_cargo" "$HOME/.completions/_pyenv"
add_tool_completions; command ls "$HOME/.completions"`)).toBe('_pyenv')
    })
  })

  describe('in Bash', () => {
    const tab = (tool: string) => `_adaptive_complete_bash ${tool}; echo "rc=$?"; complete -p ${tool}`

    it('replaces itself with the script of the tool', () => {
      expect(run('bash', tab('uv'))).toBe('rc=124\ncomplete -F _uv uv')
    })

    it.each(['rg', 'gh', 'claude'])('uses the help of %s when no script works', tool => {
      expect(run('bash', tab(tool))).toBe(
        `rc=124\ncomplete -o bashdefault -o default -F _adaptive_complete_help_bash ${tool}`
      )
    })

    it('prefers completions that bash-completion finds', () => {
      expect(run('bash', `__load_completion() { complete -W host "$1"; }; ${tab('uv')}; cat "$CALLS"`))
        .toBe("rc=124\ncomplete -W 'host' uv")
    })

    it('completes commands, or options after a dash', () => {
      expect(run('bash', `
COMP_WORDS=(claude mcp l) COMP_CWORD=2; _adaptive_complete_help_bash claude l; echo "\${COMPREPLY[*]}"
COMP_WORDS=(claude --a) COMP_CWORD=1; _adaptive_complete_help_bash claude --a; echo "\${COMPREPLY[*]}"
COMP_WORDS=(gh p) COMP_CWORD=1; _adaptive_complete_help_bash gh p; echo "\${COMPREPLY[*]}"`))
        .toBe('list\n--add-dir --allowedTools --allowed-tools\npr')
    })
  })

  describe.skipIf(!shells.includes('zsh'))('in zsh', () => {
    it('replaces the stub with the script of the tool and runs it, once', () => {
      expect(run('zsh', `
alias echo='print ALIASED'
_adaptive_complete_zsh uv a; _uv b; cat "$CALLS"`))
        .toBe('UV: a\nUV: b\nuv generate-shell-completion zsh')
    })

    it('describes the commands of the help', () => {
      expect(run('zsh', `
_describe() { echo "\${@[-2]}: \${(P)@[-1]}"; }
words=(claude mcp "") CURRENT=3; _adaptive_complete_zsh claude`))
        .toBe('command: add:Add a server list:List servers')
    })

    it('completes file names for a tool that is not installed', () => {
      expect(run('zsh', '_default() { echo files; }; has_command() { return 1; }; _adaptive_complete_zsh uv; cat "$CALLS"'))
        .toBe('files')
    })

    it('lets a completion installed elsewhere win', () => {
      expect(run('zsh', `
mkdir -p "$dir/site"; echo '#compdef uv' > "$dir/site/_host_uv"
fpath=("$dir/site" $fpath); add_tool_completions
autoload -Uz compinit; compinit -u -D
echo "\${_comps[uv]} \${_comps[claude]}"; cat "$CALLS"`)).toBe('_host_uv _claude')
    })
  })
})
