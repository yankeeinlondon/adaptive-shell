import { describe, it, expect } from 'vitest'
import { isWSL } from "../helpers"
import { fixture, runInTestDir } from '../helpers/lang-py'

// Skip on WSL: These tests require yq which may not be reliably installable on WSL
// in GitHub Actions. The ensure_install() in lang-py.sh calls exit 1 if yq
// installation fails, causing all tests to fail with exit code 1.
describe.skipIf(isWSL)("lang-py", { concurrent: true }, () => {
  describe('get_py_linter_by_dep()', () => {
    it('should detect ruff in dev dependencies', () => {
      const result = runInTestDir('bash', fixture('linter-dep-ruff'), 'get_py_linter_by_dep')
      expect(result.code).toBe(0)
      expect(result.stdout).toBe('ruff')
    })

    it('should detect flake8 in dev dependencies', () => {
      const result = runInTestDir('bash', fixture('linter-dep-flake8'), 'get_py_linter_by_dep')
      expect(result.code).toBe(0)
      expect(result.stdout).toBe('flake8')
    })

    it('should detect pylint in dev dependencies', () => {
      const result = runInTestDir('bash', fixture('linter-dep-pylint'), 'get_py_linter_by_dep')
      expect(result.code).toBe(0)
      expect(result.stdout).toBe('pylint')
    })

    it('should detect mypy in dev dependencies', () => {
      const result = runInTestDir('bash', fixture('linter-dep-mypy'), 'get_py_linter_by_dep')
      expect(result.code).toBe(0)
      expect(result.stdout).toBe('mypy')
    })

    it('should detect pyright in dev dependencies', () => {
      const result = runInTestDir('bash', fixture('linter-dep-pyright'), 'get_py_linter_by_dep')
      expect(result.code).toBe(0)
      expect(result.stdout).toBe('pyright')
    })

    it('should return 1 when no linter is found', () => {
      const result = runInTestDir('bash', fixture('linter-dep-none'), 'get_py_linter_by_dep')
      expect(result.code).toBe(1)
    })

    it('should prioritize ruff over other linters', () => {
      const result = runInTestDir('bash', fixture('linter-dep-priority'), 'get_py_linter_by_dep')
      expect(result.code).toBe(0)
      expect(result.stdout).toBe('ruff')
    })
  })

  describe('get_py_linter_by_config()', () => {
    it('should detect ruff by ruff.toml', () => {
      const result = runInTestDir('bash', fixture('linter-config-ruff-toml'), 'get_py_linter_by_config')
      expect(result.code).toBe(0)
      expect(result.stdout).toBe('ruff')
    })

    it('should detect ruff by .ruff.toml', () => {
      const result = runInTestDir('bash', fixture('linter-config-ruff-dottoml'), 'get_py_linter_by_config')
      expect(result.code).toBe(0)
      expect(result.stdout).toBe('ruff')
    })

    it('should detect ruff by [tool.ruff] in pyproject.toml', () => {
      const result = runInTestDir('bash', fixture('linter-config-ruff-pyproject'), 'get_py_linter_by_config')
      expect(result.code).toBe(0)
      expect(result.stdout).toBe('ruff')
    })

    it('should detect flake8 by .flake8', () => {
      const result = runInTestDir('bash', fixture('linter-config-flake8'), 'get_py_linter_by_config')
      expect(result.code).toBe(0)
      expect(result.stdout).toBe('flake8')
    })

    it('should detect flake8 by setup.cfg [flake8] section', () => {
      const result = runInTestDir('bash', fixture('linter-config-flake8-setup'), 'get_py_linter_by_config')
      expect(result.code).toBe(0)
      expect(result.stdout).toBe('flake8')
    })

    it('should detect pylint by .pylintrc', () => {
      const result = runInTestDir('bash', fixture('linter-config-pylint'), 'get_py_linter_by_config')
      expect(result.code).toBe(0)
      expect(result.stdout).toBe('pylint')
    })

    it('should detect pylint by pylintrc', () => {
      const result = runInTestDir('bash', fixture('linter-config-pylintrc'), 'get_py_linter_by_config')
      expect(result.code).toBe(0)
      expect(result.stdout).toBe('pylint')
    })

    it('should detect mypy by mypy.ini', () => {
      const result = runInTestDir('bash', fixture('linter-config-mypy'), 'get_py_linter_by_config')
      expect(result.code).toBe(0)
      expect(result.stdout).toBe('mypy')
    })

    it('should detect mypy by .mypy.ini', () => {
      const result = runInTestDir('bash', fixture('linter-config-mypy-dot'), 'get_py_linter_by_config')
      expect(result.code).toBe(0)
      expect(result.stdout).toBe('mypy')
    })

    it('should detect pyright by pyrightconfig.json', () => {
      const result = runInTestDir('bash', fixture('linter-config-pyright'), 'get_py_linter_by_config')
      expect(result.code).toBe(0)
      expect(result.stdout).toBe('pyright')
    })

    it('should return 1 when no linter config is found', () => {
      const result = runInTestDir('bash', fixture('linter-config-none'), 'get_py_linter_by_config')
      expect(result.code).toBe(1)
    })

    it('should prioritize ruff over other linter configs', () => {
      const result = runInTestDir('bash', fixture('linter-config-priority'), 'get_py_linter_by_config')
      expect(result.code).toBe(0)
      expect(result.stdout).toBe('ruff')
    })
  })

  describe('get_py_formatter_by_dep()', () => {
    it('should detect ruff in dev dependencies', () => {
      const result = runInTestDir('bash', fixture('formatter-dep-ruff'), 'get_py_formatter_by_dep')
      expect(result.code).toBe(0)
      expect(result.stdout).toBe('ruff')
    })

    it('should detect black in dev dependencies', () => {
      const result = runInTestDir('bash', fixture('formatter-dep-black'), 'get_py_formatter_by_dep')
      expect(result.code).toBe(0)
      expect(result.stdout).toBe('black')
    })

    it('should detect yapf in dev dependencies', () => {
      const result = runInTestDir('bash', fixture('formatter-dep-yapf'), 'get_py_formatter_by_dep')
      expect(result.code).toBe(0)
      expect(result.stdout).toBe('yapf')
    })

    it('should detect autopep8 in dev dependencies', () => {
      const result = runInTestDir('bash', fixture('formatter-dep-autopep8'), 'get_py_formatter_by_dep')
      expect(result.code).toBe(0)
      expect(result.stdout).toBe('autopep8')
    })

    it('should detect isort in dev dependencies', () => {
      const result = runInTestDir('bash', fixture('formatter-dep-isort'), 'get_py_formatter_by_dep')
      expect(result.code).toBe(0)
      expect(result.stdout).toBe('isort')
    })

    it('should return 1 when no formatter is found', () => {
      const result = runInTestDir('bash', fixture('formatter-dep-none'), 'get_py_formatter_by_dep')
      expect(result.code).toBe(1)
    })

    it('should prioritize ruff over other formatters', () => {
      const result = runInTestDir('bash', fixture('formatter-dep-priority'), 'get_py_formatter_by_dep')
      expect(result.code).toBe(0)
      expect(result.stdout).toBe('ruff')
    })
  })

  describe('get_py_formatter_by_config()', () => {
    it('should detect ruff by config file', () => {
      const result = runInTestDir('bash', fixture('formatter-config-ruff'), 'get_py_formatter_by_config')
      expect(result.code).toBe(0)
      expect(result.stdout).toBe('ruff')
    })

    it('should detect black by [tool.black] in pyproject.toml', () => {
      const result = runInTestDir('bash', fixture('formatter-config-black'), 'get_py_formatter_by_config')
      expect(result.code).toBe(0)
      expect(result.stdout).toBe('black')
    })

    it('should detect yapf by .style.yapf', () => {
      const result = runInTestDir('bash', fixture('formatter-config-yapf'), 'get_py_formatter_by_config')
      expect(result.code).toBe(0)
      expect(result.stdout).toBe('yapf')
    })

    it('should detect autopep8 by setup.cfg', () => {
      const result = runInTestDir('bash', fixture('formatter-config-autopep8'), 'get_py_formatter_by_config')
      expect(result.code).toBe(0)
      expect(result.stdout).toBe('autopep8')
    })

    it('should detect isort by .isort.cfg', () => {
      const result = runInTestDir('bash', fixture('formatter-config-isort'), 'get_py_formatter_by_config')
      expect(result.code).toBe(0)
      expect(result.stdout).toBe('isort')
    })

    it('should return 1 when no formatter config is found', () => {
      const result = runInTestDir('bash', fixture('formatter-config-none'), 'get_py_formatter_by_config')
      expect(result.code).toBe(1)
    })

    it('should prioritize ruff over other formatter configs', () => {
      const result = runInTestDir('bash', fixture('formatter-config-priority'), 'get_py_formatter_by_config')
      expect(result.code).toBe(0)
      expect(result.stdout).toBe('ruff')
    })
  })
})
