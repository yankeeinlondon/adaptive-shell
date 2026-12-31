# Adaptive Shell agent guide

`AGENTS.md` links to this file, which provides shared guidance for agents working in this repository.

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
- [utils/install.sh](utils/install.sh) contains standalone installers and the `compile_neovim` source-build helper. [programs/initialize.sh](programs/initialize.sh) provides system initialization and package setup.
- [utils/proxmox-api.sh](utils/proxmox-api.sh) and [utils/proxmox-utils.sh](utils/proxmox-utils.sh) provide Proxmox VE helpers.

## Host bootstrap

`adaptive.sh` offers setup on the first interactive startup with a terminal and records the run in `~/.adaptive-initialized`. Run `adaptive_bootstrap` manually to revisit the offers. Platform-specific install paths cover macOS, Linux distributions including NixOS, and Windows Git Bash.

1. **Starship prompt.** Offer installation before checking the prompt format. The optional `username@hostname` format uses a bold username and dim `@hostname` in distinct colors. An existing two-color prompt keeps its colors when restyled. Fresh configs use [resources/starship.toml](resources/starship.toml).
2. **Shell.** Offer to switch a Bash login shell to zsh or upgrade Bash 3.
    - The switch copies the Bash history into zsh's, without asking, through `copy_bash_history_to_zsh`. It converts the format, skips commands zsh already has, leaves the Bash history as it is, and adds history settings to `.zshrc` when zsh does not save its history.
3. **Build tools.** Offer the host compiler and linker as a separate choice. On macOS, opening the Xcode Command Line Tools dialog leaves a follow-up to finish the installation.
4. **Core utilities.** On Debian and Ubuntu, report whether Nala is installed and offer it from the configured APT sources. Offer missing `curl`, `git`, `wget`, `fzf`, `gh`, `eza`, `dust`, `jq`, `fx`, and ripgrep (`rg`). An existing `exa` satisfies the `eza` check. `fx` can fall back to an upstream release binary.
    - Then, on Debian and Ubuntu, check for the Rex terminal multiplexer. Offer to install it with Rex's own script, which adds its APT repository and pins it above the unrelated Perl package that is also named `rex`. Never use a plain `apt install rex`, and skip the offer when the Perl package is installed.
    - Report a Rex that APT does not manage and offer to move it to the package on the same release channel. Point the systemd units and drop-ins that name the old binary at `/usr/bin/rex` before removing it. Only binaries where Rex's script puts them (`~/.local/bin`, `/usr/local/bin`) are removed; others get a follow-up. Restart the user's service only when it is idle, because a restart ends the programs in its sessions, and leave a follow-up otherwise.
    - Offer to start Rex with the host through `rex server install` when no Rex service is enabled and systemd is running.
5. **Python.** Check and offer `uv`.
6. **JavaScript.** Check Node.js and npm individually and offer the missing tools together. Use `n` to move a Node.js older than 24 to version 24, asking first when Node.js was already installed. Windows, NixOS, and Alpine keep their packaged version. Bun has its own offer.
7. **Rust and just.** Offer Rust or the missing `cargo-binstall`. An accepted `cargo-binstall` install updates stable Rust and Cargo, then builds with `rustup run stable cargo`. This step relies on the previously offered build tools. After the Rust offer, ask whether to install `just` if it is missing. Prefer `cargo binstall just`, then the host package manager or the official installer.
8. **Neovim.** Warn when the active `nvim` is older than v0.12.0 and offer a stable upgrade or a fresh install. Offer Tree-sitter CLI (`tree-sitter`) when missing or older than 0.26.1, including on hosts with modern Neovim. Prefer upstream archives where supported, verify the new binaries before activating them, and give them PATH precedence.
9. **AI agents.** Offer the missing Claude Code, Codex, OpenCode, Antigravity, and Pi CLIs when `curl` is available. Installers must not prompt. Pi is installed with npm and requires Node.js 24, because its own installer prompts on `/dev/tty`.
10. **Post-quantum SSH.** Check for OpenSSH support for `ssh-mldsa44-ed25519` (final in 10.6), the user key `~/.ssh/id_mldsa44_ed25519`, an RSA 4096 fallback key for hosts such as GitHub, and a host key when a Linux SSH server is installed. Offer whatever is missing. Before anything reads the SSH config, and again after changes, set private keys in `~/.ssh` to mode 400 and `config`, the files it includes from there, `authorized_keys`, `known_hosts` and `environment` to 600, without asking. Leave symlinks alone. Debian 13 installs OpenSSH from `trixie-backports`. Arch gets a follow-up because upgrading one package there is unsafe. macOS covers outgoing logins through Homebrew or MacPorts.
    - OpenSSH 10.4 and 10.5 only have the experimental `ssh-mldsa44-ed25519@openssh.com` type, which 10.6 cannot use. Count them as unsupported and offer the upgrade from the host's package sources, never a source build. Where those lack 10.6, the host stays on RSA 4096 with a follow-up, which is not a failure, and the later steps still run. After an upgrade, archive experimental user and host keys and create new ones. Never send an experimental key to a host. Do not upgrade while `sshd_config` names the experimental type, because the new sshd would refuse to start. Read the server path and its `-h`, `-f`, and `-o` options from the systemd service, since an override can run another build than `/usr/sbin/sshd`.
    - Check the effective client configuration with `ssh -G` before SSH setup and before activating a candidate client. Show OpenSSH's diagnostic if configuration parsing fails. When a supported OpenSSH is shadowed on PATH, offer to link its tools into `~/.local/share/adaptive/ssh/bin`. A hand-made link like `~/.local/bin/ssh` is followed to the full installation. Windows gets wrappers and a follow-up to set Git's `core.sshCommand`. The step also warns about older SSH clients configured in Git or the macOS SSH agent.
    - Archive the default keys that the new ones replace beside them as `<name>_old` (then `_old2` and so on), along with their public key and certificate. An `id_rsa` smaller than 4096 bits is archived before its replacement is created and restored if creation fails. An existing RSA 4096 key stays as the fallback. `id_ed25519` and `id_ecdsa` are archived only once the post-quantum key exists and this OpenSSH supports it. Hardware-backed `_sk` keys and keys under other names are left alone. Remove the `~/.ssh/adaptive-rsa-4096` key that an earlier bootstrap staged.
    - On macOS, Linux, and Windows with a capable OpenSSH client, offer to rewrite the `IdentityFile` lines in `~/.ssh/config` and its includes. The post-quantum key goes above `id_rsa`, and a key that was archived or removed gives way to both. Save the originals under `~/.local/share/adaptive/ssh/config-backups/`, outside the reach of `Include` patterns, and restore them if `ssh -G` rejects the result. Windows can use up-to-date Git for Windows or a portable Git distribution under `~/.local/share/adaptive/ssh/portable-git` for outgoing SSH keys. Older clients get an upgrade follow-up, since replacing a running Git Bash installation can disrupt it.
    - Then resolve every concrete SSH host alias and, on every run, check without prompting that the host accepts the post-quantum key, or the RSA 4096 key as a fallback. Offer to register both keys on the hosts that need them, logging in with the RSA key if it already works, then the archived copy of the key the host names, any other archived key, a named key still in place, and `id_rsa`. Verify each new key on a fresh connection by checking the fingerprint used for successful authentication. Git hosting services are only checked and get a registration follow-up, and unreachable hosts get a follow-up to run the bootstrap again. `~/.local/share/adaptive/ssh/hosts` only records hosts that hold the post-quantum key but whose OpenSSH cannot use it, against a checksum of the new keys, so they are not offered again. A prompt for unfinished migrations is written to `~/.local/share/adaptive/ssh/update-authorized-keys.md`.
    - While archived keys are still in `~/.ssh`, `warn_archived_ssh_keys` names them each time `adaptive.sh` is sourced in an interactive shell.
    - On a Proxmox node, where `~/.ssh/authorized_keys` is the cluster's shared `/etc/pve/priv/authorized_keys`, offer to append this node's post-quantum and RSA 4096 public keys to it. Only append: Proxmox registers each node's `id_rsa` there itself and uses it between nodes.
    - On macOS and Linux, when `~/.ssh/authorized_keys` has logins without a post-quantum key, ask the hosts in `~/.ssh/config`, without prompting, for their own post-quantum and RSA 4096 public keys and offer to add them. A host must sign them with an older key that is already listed, since a public key alone proves nothing. The new lines keep that key's options and comment, and older keys are never removed. Windows hosts are not asked.
    - Report the logins in `~/.ssh/authorized_keys` that have no post-quantum key, grouped by key comment. Logins with only RSA keys of 4096 bits or more use the accepted fallback and are listed on their own. Anything weaker gets a warning and a follow-up.
11. **Environment file.** When `~/.env` exists and is not mode 400, offer to set it. Skip Windows and filesystems that do not store POSIX modes, which `_stores_file_modes` tests with a temporary file. A file owned by another user gets a follow-up.
    - `warn_exported_secrets` warns each time `adaptive.sh` is sourced in an interactive shell while `~/.zshrc` or `~/.bashrc` exports a variable with `TOKEN` or `API_KEY` in its name. It prints names, never values, and suggests `~/.env`, which `adaptive.sh` loads and exports.
12. **History suggestions.** Offer the tool that completes the current command from history in grey: zsh-autosuggestions when zsh is the caller or login shell, otherwise ble.sh, which needs Bash 4. A tool already named in the startup files counts as installed. [utils/suggestions.sh](utils/suggestions.sh) finds and loads both.
    - Install zsh-autosuggestions from the host's packages, or clone it into `~/.zsh`. `adaptive.sh` loads any installed copy. When the calling zsh has no `SAVEHIST`, offer to add history settings to `.zshrc`, since suggestions would otherwise only cover the current session.
    - Install ble.sh from its nightly build into `~/.local/share/blesh`. It replaces Bash's line editor, so `adaptive.sh` loads it only when `~/.adaptive-suggestions` records that the user accepted. Source it outside any function, as ble.sh requires.
13. **Prompt editing.** Offer Ctrl+X Ctrl+E in the interactive caller shell and store acceptance in `~/.adaptive-prompt-edit`. The offer is skipped when `edit_prompt` is already available or `zoxide` is installed.

Managed Neovim and Tree-sitter releases live under `~/.local/share/adaptive/`. `use_adaptive_editor_paths` activates them during startup and refreshes PATH in the caller after a manual bootstrap. It also recognizes tree-hugger installed separately with `install_tree_hugger`.

Every `confirm` prompt defaults to Yes. Do not pass `n` as the default.

The Bash child reports installs, failures, and follow-ups under `Installed`, `Failed`, and `TODO`. `TODO` is a list indented four spaces like the status bullets, with one follow-up per line and its paths in reverse video, like inline code; an item may carry `{{TAG}}` markers for further emphasis. Indent status bullets under numbered sections by four spaces. Route host-changing installer commands through `_bootstrap_exec` so [bootstrap tests](tests/helpers/bootstrap.ts) can record calls and mock failures.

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
