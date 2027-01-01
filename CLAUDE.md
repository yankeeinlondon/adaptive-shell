# Adaptive Shell agent guide

`AGENTS.md` links to this file, which provides shared guidance for agents working in this repository.

## Git workflow

This repository only uses the `main` branch. Commit and push there.

- Never create, switch to or push another branch without asking first. This overrides any default to branch before committing or to open a pull request.
- Check the branch before starting work. If it is not `main`, say so and ask before changing or committing anything.

## Repository Overview

Adaptive Shell provides system configuration, environment setup, and shell utilities for macOS, Linux, and Windows Git Bash. Source `~/.config/sh/adaptive.sh` from a Bash or zsh startup file.

## Core Architecture

### Script Dependencies

- [adaptive.sh](adaptive.sh) resolves and exports `ADAPTIVE_SHELL`, loads utilities and reports, discovers executable paths, and sets up aliases and completions in the caller's shell.
- [utils.sh](utils.sh) loads the shared modules under `utils/`, including color, logging, type checking, text, filesystem, OS, and command detection helpers.
- [utils/detection.sh](utils/detection.sh) implements cross-shell command detection and loads [utils/os.sh](utils/os.sh) for OS and distro probes.

### Key Modules

- [utils/bootstrap.sh](utils/bootstrap.sh) runs the interactive host setup in a Bash child process.
- [reports/paths.sh](reports/paths.sh) discovers common executable directories. [utils/env.sh](utils/env.sh) gives Adaptive-managed editor binaries precedence in both the child and caller shells.
- [reports/aliases.sh](reports/aliases.sh) generates aliases from available commands such as `kubectl`, `nvim`, `lazygit`, and `eza` or `exa`.
- [utils/completions.sh](utils/completions.sh) loads Bash and zsh completions for the tools that the bootstrap offers, plus fzf's keys. Nothing runs until Tab is first pressed for a tool. It then runs the tool's own generator once per shell, or reads commands and options from `--help`, kept in memory for 30 seconds because config, logins and project extensions change it. Do not cache completions on disk. Completions from packages or the user win, so `completions/zsh/`, which holds one stub per tool, goes last in `fpath`. A test checks that the stubs match `ADAPTIVE_COMPLETION_TOOLS`.
- [utils/rex.sh](utils/rex.sh) detects the Rex terminal (`is_rex`) and its server (`runs_rex_server`, `runs_rex_server_with_tailscale`, `rex_server_starts_with_machine`) in Bash and zsh without changing the host.
- [utils/install.sh](utils/install.sh) contains standalone installers and the `compile_neovim` source-build helper. [programs/initialize.sh](programs/initialize.sh) provides system initialization and package setup.
- [utils/proxmox-api.sh](utils/proxmox-api.sh) and [utils/proxmox-utils.sh](utils/proxmox-utils.sh) provide Proxmox VE helpers.

## Host bootstrap

`adaptive.sh` offers setup on the first interactive startup with a terminal and records the run in `~/.adaptive-initialized`. See [Bootstrap state](#bootstrap-state) for what else that file holds. Run `adaptive_bootstrap` manually to revisit the offers. Platform-specific install paths cover macOS, Linux distributions including NixOS, and Windows Git Bash.

1. **Starship prompt.** Offer installation before checking the prompt format. The optional `username@hostname` format uses a bold username and dim `@hostname` in distinct colors. An existing two-color prompt keeps its colors when restyled. Fresh configs use [resources/starship.toml](resources/starship.toml).
2. **Shell.** Offer to switch a Bash login shell to zsh or upgrade Bash 3.
    - The switch copies the Bash history into zsh's, without asking, through `copy_bash_history_to_zsh`. It converts the format, skips commands zsh already has, leaves the Bash history as it is, and adds history settings to `.zshrc` when zsh does not save its history.
3. **Build tools.** Offer the host compiler and linker as a separate choice. On macOS, opening the Xcode Command Line Tools dialog leaves a follow-up to finish the installation.
4. **Core utilities.** On Debian and Ubuntu, report whether Nala is installed and offer it from the configured APT sources. Offer missing `curl`, `git`, `wget`, `fzf`, `gh`, `eza`, `dust`, `jq`, `fx`, and ripgrep (`rg`). An existing `exa` satisfies the `eza` check. `fx` can fall back to an upstream release binary.
    - Then, on Debian and Ubuntu, check for the Rex terminal multiplexer. Offer to install it with Rex's own script, which adds its APT repository and pins it above the unrelated Perl package that is also named `rex`. Never use a plain `apt install rex`, and when the Perl package is installed, warn and offer to remove it before offering Rex.
    - Report a Rex that APT does not manage and offer to move it to the package on the same release channel. Point the systemd units and drop-ins that name the old binary at `/usr/bin/rex` before removing it. Only binaries where Rex's script puts them (`~/.local/bin`, `/usr/local/bin`) are removed; others get a follow-up. Restart the user's service only when it is idle, because a restart ends the programs in its sessions, and leave a follow-up otherwise.
    - Offer to start Rex with the host through `rex server install` when no Rex service is enabled and systemd is running. In a Rex session, leave this to step 11.
5. **Python.** Check and offer `uv`.
6. **JavaScript.** Check Node.js and npm individually and offer the missing tools together. Use `n` to move a Node.js older than 24 to version 24, asking first when Node.js was already installed. Windows, NixOS, and Alpine keep their packaged version. Bun has its own offer.
7. **Rust and just.** Offer Rust or the missing `cargo-binstall`. An accepted `cargo-binstall` install updates stable Rust and Cargo, then builds with `rustup run stable cargo`. This step relies on the previously offered build tools. After the Rust offer, ask whether to install `just` if it is missing. Prefer `cargo binstall just`, then the host package manager or the official installer.
8. **Neovim.** Warn when the active `nvim` is older than v0.12.0 and offer a stable upgrade or a fresh install. Offer Tree-sitter CLI (`tree-sitter`) when missing or older than 0.26.1, including on hosts with modern Neovim. Prefer upstream archives where supported, verify the new binaries before activating them, and give them PATH precedence. Then offer `luacheck` when missing, from the host package manager or the upstream x86_64 binary for Linux and Windows.
9. **AI agents.** Offer the missing Claude Code, Codex, OpenCode, Antigravity, and Pi CLIs when `curl` is available. Installers must not prompt. Pi is installed with npm and requires Node.js 24, because its own installer prompts on `/dev/tty`.
10. **Post-quantum SSH.** Bring this host to OpenSSH 10.6 or newer, client and server, for `ssh-mldsa44-ed25519` keys, with an RSA 4096 key as the fallback. The step reports in four parts, **Keys**, **Outgoing** (`~/.ssh/config`), **Incoming** (`~/.ssh/authorized_keys`) and **GitHub**, plus **Proxmox cluster** and **Archived keys** when they apply. Local changes happen without asking: creating keys, archiving keys, linking tools, rewriting `IdentityFile` lines and setting file modes. Changes on other machines, upgrades that touch more than OpenSSH, and edits to the SSH server's settings ask first.
    - **Reporting.** Lines start with a green `✓`, a red `✗`, a yellow `⚠`, a dim `•` for detail, or a cyan `→` for a follow-up, which also goes into the end-of-run summary. Wrap at 80 columns and put long paths and lists on nested lines. Parenthesized text is italic. Use the `_ssh_ok`, `_ssh_fail`, `_ssh_warn`, `_ssh_note`, `_ssh_item`, `_ssh_text`, `_ssh_next`, `_ssh_hint` and `_ssh_heading` helpers in [utils/bootstrap-ssh.sh](utils/bootstrap-ssh.sh). Group hosts with the same good result on one line.
    - **Permissions.** Before anything reads the SSH config, and again after changes, set private keys in `~/.ssh` to mode 400 and `config`, the files it includes from there, `authorized_keys`, `known_hosts` and `environment` to 600. Leave symlinks alone.
    - **Upgrading OpenSSH.** Check first which version the package sources offer. When it is below 10.6, say so and skip the upgrade. Upgrade without asking when only the OpenSSH packages would change; otherwise list what else would change and ask. On Arch the upgrade is `pacman -Syu`, and the question names the risks, such as a new kernel. Debian 13 installs from `trixie-backports`. Installer output goes to `~/.local/share/adaptive/logs/openssh-upgrade.log` and only its errors are shown. Wait up to two minutes while another program holds apt's lock. Never build OpenSSH from source.
    - **Experimental keys.** OpenSSH 10.4 and 10.5 only have the experimental `ssh-mldsa44-ed25519@openssh.com` type, which 10.6 cannot use. Count them as unsupported. Before upgrading while `sshd_config` names that type, ask once, back up the file, remove the name and check the current sshd accepts the result; restore it and keep OpenSSH otherwise. After the upgrade, archive experimental user and host keys and create new ones. Without 10.6, keep the experimental key. Never send an experimental key to a host. Read the server path and its `-h`, `-f` and `-o` options from the systemd service, since an override can run another build than `/usr/sbin/sshd`; an older server build is only reported.
    - **Platforms.** On Windows, explain that Git for Windows must be updated outside Git Bash and mention the portable Git under `~/.local/share/adaptive/ssh/portable-git`. On macOS, upgrade outgoing logins through Homebrew or MacPorts, and report the server Apple ships: whether Remote Login is on, and whether a newer macOS this Mac can run is available. Where OpenSSH cannot reach 10.6, the host still gets the RSA 4096 key and the archiving, and the step says why.
    - **Client configuration.** Check the effective configuration with `ssh -G` before SSH setup and before activating a candidate client, and show OpenSSH's diagnostic when it fails. When the upgraded client rejects Apple's `UseKeychain`, add `IgnoreUnknown UseKeychain` with a backup. When a supported OpenSSH is shadowed on PATH, link its tools into `~/.local/share/adaptive/ssh/bin`, following a hand-made link like `~/.local/bin/ssh` to the full installation. On Windows, also set Git's `core.sshCommand`. Warn about older SSH clients configured in Git or the macOS SSH agent.
    - **Keys.** Archive the default keys that the new ones replace beside them as `<name>_old` (then `_old2` and so on), along with their public key and certificate. RSA 4096 is preferred over elliptic-curve keys, so `id_ed25519`, `id_ecdsa` and `id_dsa` are archived once a usable post-quantum key or an RSA 4096 key exists. An `id_rsa` smaller than 4096 bits is archived before its replacement is created and restored if creation fails. List keys under other names, which are left alone, as are hardware-backed `_sk` keys. Remove the `~/.ssh/adaptive-rsa-4096` key that an earlier bootstrap staged. Key creation keeps `ssh-keygen`'s passphrase prompt.
    - **Outgoing.** Rewrite the `IdentityFile` lines in `~/.ssh/config` and its includes: the post-quantum key goes above `id_rsa`, a line for an archived key moves to the replacement, and a line for a deleted key is removed. Name the hosts each change affects. Save the originals under `~/.local/share/adaptive/ssh/config-backups/` and restore them if `ssh -G` rejects the result. Report files the step may not edit and keys the config names that do not exist. Then check every concrete host alias without prompting, describe ssh errors in plain words, and offer to register the new keys on hosts that need them, logging in with the RSA key if it works, then archived keys, then a named key and `id_rsa`. Verify each new key on a fresh connection by its fingerprint and say which older key got in. Remove an old experimental key from a host while adding the new ones. Say so when the config names no hosts. Git hosting services are only checked; GitLab gets an offer through `glab`. `~/.local/share/adaptive/ssh/hosts` records hosts that hold the post-quantum key but cannot use it. An `ssh-failed.<alias>` line in `~/.adaptive-initialized` records a host where adding the keys failed, until it succeeds or the host accepts the post-quantum key. The next run asks about those separately, notes that the prior attempt was unsuccessful, and defaults to No. Declining is not a failed attempt. A prompt for hosts the step could not finish is written to `~/.local/share/adaptive/ssh/update-authorized-keys.md`.
    - **GitHub.** Find the key GitHub uses through `gh api user/keys`, or by probing `git@github.com`. When it is a key being archived, say so in the Keys part and offer to add `id_rsa.pub` with `gh` at the end, or say how to give `gh` access or where to add the key. When git signs commits with an archived key, offer to switch `user.signingkey` to `id_rsa`, add it to the allowed signers file and add it to GitHub as a signing key. Keep the old signing key on GitHub.
    - **Proxmox.** On a node, where `~/.ssh/authorized_keys` is the cluster's shared `/etc/pve/priv/authorized_keys`, offer to append this node's new public keys. Only append. Replace a node's smaller `id_rsa` only after its new key reaches the shared file, and keep the old one when the cluster has no quorum or the offer is declined.
    - **Incoming.** On macOS and Linux, count the logins in `~/.ssh/authorized_keys` by their strongest key as post-quantum (`⚠` at 0, `✓` above), RSA 4096, hardware security keys and older (`✗`), with the RSA sizes read from the keys. Mark keys limited to one command and keys without a comment, and list certificate authorities on their own line. Ask the hosts in `~/.ssh/config`, without prompting, for their newer public keys, which a host must sign with a key already listed; offer to add them with that key's options and comment, then offer to remove an older key the machine has archived on its side. Windows hosts are not asked. For the other machines, show the `ssh-copy-id` command to run there.
    - **Archived keys.** Once every host was checked and none needs the new keys, offer to delete archived keys that were not archived in this run and that GitHub does not use, and remove their `IdentityFile` lines. While archived keys are still in `~/.ssh`, `warn_archived_ssh_keys` names them each time `adaptive.sh` is sourced in an interactive shell.
11. **Rex server.** Only in a Rex session, which includes SSH logins from a Rex terminal because `TERM` is passed on. When no service runs the server, offer to install it, then ask about a Tailscale node named `{hostname}-rex`. When it is installed but would not start with the machine, say so and offer to fix that, keeping the name of a connected node. Install through the host package manager: Rex's installer adds its own repository on Linux, and the `rex` package in the distributions' repositories and Homebrew is an unrelated Perl tool. `rex server install` only enables `rex.socket`, which waits for a local `rex` command, so also enable `rex.service` and check lingering. `rex server tailscale on` ends with the server, so a drop-in adds `--tailscale` to the user service. Never restart a running server, since that ends its sessions. NixOS and Tailscale on a shared server get a follow-up.
    - On macOS the Rex app runs the server and only the user can make it open at login, so never ask: warn with a follow-up when it does not. Read the Login Items through LaunchServices, as `_mac_opens_at_login` does, because System Events and `sfltool` wait for a permission.
12. **Environment file.** When `~/.env` exists and is not mode 400, offer to set it. Skip Windows and filesystems that do not store POSIX modes, which `_stores_file_modes` tests with a temporary file. A file owned by another user gets a follow-up.
    - `warn_exported_secrets` warns each time `adaptive.sh` is sourced in an interactive shell while `~/.zshrc` or `~/.bashrc` exports a variable with `TOKEN` or `API_KEY` in its name. It prints names, never values, and suggests `~/.env`, which `adaptive.sh` loads and exports.
13. **History suggestions.** Offer the tool that completes the current command from history in grey: zsh-autosuggestions when zsh is the caller or login shell, otherwise ble.sh, which needs Bash 4. A tool already named in the startup files counts as installed. [utils/suggestions.sh](utils/suggestions.sh) finds and loads both.
    - Install zsh-autosuggestions from the host's packages, or clone it into `~/.zsh`. `adaptive.sh` loads any installed copy. When the calling zsh has no `SAVEHIST`, offer to add history settings to `.zshrc`, since suggestions would otherwise only cover the current session.
    - Install ble.sh from its nightly build into `~/.local/share/blesh`. It replaces Bash's line editor, so `adaptive.sh` loads it only when `~/.adaptive-suggestions` records that the user accepted. Source it outside any function, as ble.sh requires.
14. **Prompt editing.** Offer Ctrl+X Ctrl+E in the interactive caller shell and store acceptance in `~/.adaptive-prompt-edit`. The offer is skipped when `edit_prompt` is already available or `zoxide` is installed.

Managed Neovim and Tree-sitter releases live under `~/.local/share/adaptive/`. `use_adaptive_editor_paths` activates them during startup and refreshes PATH in the caller after a manual bootstrap. It also recognizes tree-hugger installed separately with `install_tree_hugger`.

Every `confirm` prompt defaults to Yes. Do not pass `n` as the default. The one exception is the offer to add keys to SSH hosts where an earlier attempt failed.

The Bash child ends with a summary of the run under `Summary · <host>`, with `✓ changed`, `✗ failed` and `→ next` blocks. Each entry is one bullet prefixed by its step, wrapped to 80 columns, with paths in reverse video like inline code; an entry may carry `{{TAG}}` markers for further emphasis. Steps record entries in `BOOTSTRAP_INSTALLED`, `BOOTSTRAP_FAILED` and `BOOTSTRAP_TODO`. A follow-up also appears inline under the line it belongs to, so only record ones the caller has to act on. Indent status bullets under numbered sections by four spaces. Route host-changing installer commands through `_bootstrap_exec` so [bootstrap tests](tests/helpers/bootstrap.ts) can record calls and mock failures.

### Bootstrap state

When a bootstrap step has to remember something between runs, consider `~/.adaptive-initialized` first, before adding another state file.

- The file existing at all means the first run is over. It also holds one `key=value` line per recorded value, and can be empty.
- Read and write values with `_bootstrap_state_get <key>` and `_bootstrap_state_set <key> [value]` from [utils/bootstrap.sh](utils/bootstrap.sh). Setting a key without a value removes it.
- Prefix keys with the step they belong to, as in `ssh-failed.<alias>=<result> <date>`, and list new ones here.
- Never truncate or delete the file, since that loses the other values. Do not store secrets in it.
- Remove a value once it no longer applies, so a later run does not act on old results.

Older preferences keep their own files: `~/.adaptive-prompt-edit`, `~/.adaptive-suggestions` and `~/.local/share/adaptive/ssh/hosts`.

## Static Analysis

Use `static.sh` to inspect shell functions.

```bash
# Get a JSON function summary for a file or directory
./static.sh ./utils

# Use the same function from a Bash session
source ./static.sh
bash_functions_summary ./utils/logging.sh
```

The summary includes the following fields and findings.

- Function names, arguments, descriptions from comment blocks
- File locations and line ranges
- Duplicate function detection

## Common Development Commands

```bash
# Source the adaptive configuration
source ~/.config/sh/adaptive.sh

# View all available utility functions
./reports/fns.sh

# Filter functions by glob pattern
./reports/fns.sh "is_*"        # functions starting with "is_"
./reports/fns.sh "*debug*"     # functions containing "debug"

# Test color utilities
./tests/demos/color-demo.sh

# Initialize a Debian system with standard tools
./programs/initialize.sh
```

## Code Conventions

### Function Patterns

- Functions use lowercase with underscores: `function_name()`
- Local variables declared with `local -r` for readonly or `local` for mutable
- Error handling via `panic()` for fatal errors, `error()` for recoverable ones
- Debug output via `debug "function_name" "message"` pattern
- Return values: 0 for success/true, 1 for failure/false

### Function Documentation

Document functions with comment blocks immediately above the function definition:

```bash
# function_name <arg1> [optional_arg2]
#
# Description of what the function does.
# Can span multiple lines.
function function_name() {
    # implementation
}
```

The static analysis tool extracts the function signature and description.

- First line matching function name becomes the arguments specification
- Remaining lines become the description
- Empty line after first line is automatically stripped

### Source guards

A source guard holds a fingerprint of the function names in its file, so that open shells with an older version load the file again. After adding, renaming or removing a function in a guarded file, run `pnpm test tests/unit/source-guards.test.ts` and put the value it reports in the guard. See [docs/how-to-do-good-sourcing.md](docs/how-to-do-good-sourcing.md).

### Variable Conventions

- Use `ADAPTIVE_SHELL` and the existing `ROOT` and `UTILS` variables for script paths.
- Color variables from color.sh: `${BOLD}`, `${RESET}`, `${RED}`, etc.
- Use utility functions like `is_empty`, `not_empty`, `contains`, `starts_with` for string operations

### Command Detection

The repository uses two functions for detecting commands and functions:

- **`has_command <cmd>`** - Checks for actual executables in PATH or shell builtins. Explicitly excludes shell functions to support the "wrapper function" pattern where a function prompts to install a missing tool.
- **`has_function <name>`** - Checks only for shell functions, ignoring executables, aliases, and builtins.

| Function | Executables | Builtins | Functions |
|----------|-------------|----------|-----------|
| `has_command` | ✓ | ✓ | ✗ |
| `has_function` | ✗ | ✗ | ✓ |

The detection methods depend on the shell.

- Bash: `type -P` (executables) and `type -t` (type classification)
- Zsh: `whence -p` (executables) and `whence -w` (type classification)

**ZSH GOTCHA - `path` and `PATH` are tied:** In zsh, the lowercase `path` array is tied to the `PATH` scalar. Declaring `local path` creates a local empty array which also empties `PATH` in that scope! Always use alternative names like `dir_path` or `item_path`.

**Wrapper Function Pattern:**

```bash
# Define a wrapper that prompts to install on first use
if ! has_command "cargo"; then
    function cargo() {
        logc "Rust is not installed."
        if confirm "Install now?"; then
            install_rust && unset -f cargo
        fi
    }
fi
```

This pattern works because `has_command "cargo"` returns false for the wrapper function, so subsequent checks still correctly identify that cargo is not installed.

### Shell Compatibility

- Keep bootstrap and shell startup code compatible with Bash 3.2. Code sourced by `adaptive.sh` also needs to work in zsh.
- Check a standalone script's shell requirements before running it. For example, `reports/fns.sh` uses Bash 4 associative arrays.
- You should not assume the availability of tools outside of bash (e.g., ripgrep, etc.)
  - If you want to use these tools always create a function which abstracts the functionality and make sure that this function has a fallback or at least a graceful error message
- Use `get_shell()` to detect current shell
- Shell-specific operations wrapped in conditionals (`is_bash()`, `is_zsh()`, `is_fish()`)

### Color Utilities

The `utils/color.sh` module provides RGB colorization and ANSI styles.


- Use `setup_colors` to initialize standard ANSI color variables (`${RED}`, `${BOLD}`, etc.)
- Use `rgb_text "R G B" "text"` for custom RGB foreground colors
- Use `rgb_text "R G B / R2 G2 B2" "text"` for foreground + background
- Use `rgb_text "/ R G B" "text"` for background only
- Use `colorize` to convert `{{TAG}}` markers to color variables (e.g., `{{RED}}`, `{{BOLD}}`)
- Predefined color functions: `orange`, `tangerine`, `slate_blue`, `lime`, `pink`, etc.
- Each has variants: plain, `_backed` (dark text, colored bg), `_highlighted` (colored text + muted bg)
- Background-only functions: `bg_*` (e.g., `bg_light_blue`, `bg_dark_gray`)
- Use `remove_colors` to unset all color variables

### Text wrapping

Use `wrap_text` from [utils/text.sh](utils/text.sh) for all wrapping, and `terminal_columns` for the terminal's width. `wrap_text` splits words longer than 10 characters with a `-`, so pass `--keep-words` for paths, commands, URLs and names that people copy. Bootstrap output goes through `_bootstrap_wrap`, which does this and stops at 80 columns.

- Print bootstrap status bullets with `log_report`, not `logc`, so they wrap and align with the bullet's text.
- `confirm` wraps and indents its question only where `REPORT_PROMPT_INDENT` is set, as the bootstrap does.
- Run quick commands that print sentences through `_bootstrap_output`, which indents and wraps what they print once they end. Leave installers, prompts and login links on the terminal.

### Testing

The repository uses Vitest for automated tests and shell scripts for visual demos.

#### Automated tests

```bash
pnpm test                  # Run all tests
pnpm test:watch            # Run in watch mode
pnpm test:coverage         # Generate coverage report
pnpm test tests/unit/text.test.ts       # Run a specific test file
pnpm test tests/unit/bootstrap          # Run all bootstrap tests
```

#### Visual demos

```bash
./tests/demos/color-demo.sh    # Interactive color demonstrations
```

#### Test structure

- `tests/unit/` holds the main Vitest suite, with helper tests under `tests/helpers/`.
- `tests/demos/*-demo.sh` - Visual demonstration scripts
- `tests/helpers/` - Test framework and utilities

#### Writing tests

The repository uses a custom test framework with `sourceScript()` and Vitest custom matchers:

```typescript
import { sourceScript } from "../helpers"

// Test a function with parameters
const api = sourceScript('./utils/text.sh')('lc')('HELLO')

// Use custom matchers for readable assertions
expect(api).toBeSuccessful()       // Exit code 0
expect(api).toReturn('hello')      // Exact stdout match
expect(api).toContainInStdOut('ell')  // Stdout contains substring

// Test failure cases
const failApi = sourceScript('./utils/text.sh')('contains')('foo', 'hello world')
expect(failApi).toFail()           // Non-zero exit code
expect(failApi).toFail(1)          // Specific exit code

// Access result properties directly
expect(api.result.stdout).toBe('hello')
expect(api.result.code).toBe(0)
```

#### Host independence

Tests must pass on any host, including inside a Proxmox guest, and leave it unchanged. [tests/setup.ts](tests/setup.ts) gives each test file an empty `HOME`, removes host settings such as `PVE_*`, `ADAPTIVE_*` and `GIT_*`, and restores the environment afterwards.

- Create fixtures with `makeTestDir(name)` from [tests/helpers/sandbox.ts](tests/helpers/sandbox.ts) and remove them when done. Never write inside the checkout or at a fixed path: a stray `git` command in a fixture there can change this repository.
- Set up what a test relies on, such as a file in `HOME` or a stubbed `is_lxc`, instead of skipping the test when the host lacks it.

#### Custom matchers

- `.toBeSuccessful()` - Assert exit code 0
- `.toFail(code?)` - Assert non-zero exit code (optional: specific code)
- `.toReturn(expected)` - Assert exact stdout match
- `.toReturnTrimmed(expected)` - Assert trimmed stdout match
- `.toContainInStdOut(substring)` - Assert stdout contains string
- `.toReturnStdErr(expected)` - Assert exact stderr match
- `.toReturnStdErrTrimmed(expected)` - Assert trimmed stderr match
- `.toContainInStdErr(substring)` - Assert stderr contains string

#### Shell test helpers

Use `sourceScript()` for an individual function call and pass its initial environment through the options when needed. Use `runInShell()` for a multi-step script, including setup, arrays, pipelines, or Bash and zsh comparisons. Legacy tests also use `sourcedBash()` and `bashExitCode()`.

```typescript
import { runInShell } from "../helpers"

const result = runInShell('zsh', 'source ./utils/detection.sh && has_command printf')
expect(result.code).toBe(0)
```

See `tests/CUSTOM_MATCHERS.md` and `tests/README.md` for comprehensive testing guides.

#### Mocking external commands

For tests of `utils/install.sh`, source [tests/helpers/install-mocks.sh](tests/helpers/install-mocks.sh) after the installer to override its package managers. For bootstrap tests, use the temporary home and `_bootstrap_exec` recorder in [tests/helpers/bootstrap.ts](tests/helpers/bootstrap.ts). Keep test files small, since each file runs its tests one at a time and Git Bash starts processes slowly.

```bash
source ./utils/install.sh
source ./tests/helpers/install-mocks.sh
mock_available_commands brew port
mock_package_exists brew:jq
install_on_macos jq
get_mock_calls brew:install
```

The installation mocks expose these helpers.

- `mock_available_commands "cmd1" "cmd2"` - Set which commands `has_command` returns true for
- `mock_package_exists "brew:jq" "apt:vim"` - Set which packages "exist" in which managers
- `mock_install_succeeds "brew:jq"` - Control which installs succeed (all succeed by default)
- `reset_mocks` - Clear all mock state
- `MOCK_CALLS` array - Records all mock function calls for verification

The mock file covers macOS, Linux, and Windows package managers as well as language tools such as `cargo`, `npm`, `uv`, and `bun`. See its function definitions for the commands and subcommands it implements.

A mock on the left side of a Bash pipeline runs in a subshell. For example, a call from `nix-env -qa pkg | grep` cannot update the parent shell's `MOCK_CALLS` array. Assert against recorded install commands and verify package queries through their effects on the install path.
