import { describe, it, expect, beforeAll, afterAll } from 'vitest'
import { join } from 'path'
import { isWSL, GitFixtureManager, GitFixtureDef, COMMON_GIT_PATTERNS } from "../helpers"
import { fixture, runInTestDir } from '../helpers/lang-py'

// =============================================================================
// GIT FIXTURES - Only fixtures that require git repos (created dynamically)
// =============================================================================

const GIT_FIXTURES: Record<string, GitFixtureDef> = {
  'py-pkg-mgr-subdir-test': COMMON_GIT_PATTERNS.pkgMgrSubdir(
    'pyproject.toml', '[tool.poetry]\nname = "monorepo"',
    'poetry.lock', '# Poetry lock file',
    'src/app'
  ),
  'pyproject-repo-root': COMMON_GIT_PATTERNS.repoRoot(
    'pyproject.toml',
    '[project]\nname = "root-pkg"\nversion = "2.0.0"',
    'src/app'
  ),
  'pyproject-prefer-cwd': COMMON_GIT_PATTERNS.preferCwd(
    'pyproject.toml',
    '[project]\nname = "root-pkg"',
    'packages/app',
    '[project]\nname = "sub-pkg"'
  ),
  'requirements-repo-root': COMMON_GIT_PATTERNS.repoRoot(
    'requirements.txt',
    'requests>=2.0.0\nclick',
    'src'
  ),
  'requirements-prefer-cwd': COMMON_GIT_PATTERNS.preferCwd(
    'requirements.txt',
    'requests',
    'packages/app',
    'click'
  )
}

// =============================================================================

// Skip on WSL: These tests require yq which may not be reliably installable on WSL
// in GitHub Actions. The ensure_install() in lang-py.sh calls exit 1 if yq
// installation fails, causing all tests to fail with exit code 1.
describe.skipIf(isWSL)("lang-py", { concurrent: true }, () => {
  const gitManager = new GitFixtureManager('lang-py-git')
  const dirs: Record<string, string> = {}

  beforeAll(() => {
    Object.assign(dirs, gitManager.setup(GIT_FIXTURES))
  })

  afterAll(() => {
    gitManager.teardown()
  })

  describe('py_package_manager()', () => {
    it('should return "poetry" when poetry.lock exists', () => {
      const result = runInTestDir('bash', fixture('poetry-project'), 'py_package_manager')
      expect(result.code).toBe(0)
      expect(result.stdout).toBe('poetry')
    })

    it('should return "poetry" when pyproject.toml has [tool.poetry] section', () => {
      const result = runInTestDir('bash', fixture('poetry-no-lock'), 'py_package_manager')
      expect(result.code).toBe(0)
      expect(result.stdout).toBe('poetry')
    })

    it('should return "pipenv" when Pipfile.lock exists', () => {
      const result = runInTestDir('bash', fixture('pipenv-project'), 'py_package_manager')
      expect(result.code).toBe(0)
      expect(result.stdout).toBe('pipenv')
    })

    it('should return "pipenv" when Pipfile exists', () => {
      const result = runInTestDir('bash', fixture('pipenv-no-lock'), 'py_package_manager')
      expect(result.code).toBe(0)
      expect(result.stdout).toBe('pipenv')
    })

    it('should return "uv" when uv.lock exists', () => {
      const result = runInTestDir('bash', fixture('uv-project'), 'py_package_manager')
      expect(result.code).toBe(0)
      expect(result.stdout).toBe('uv')
    })

    it('should return "pdm" when pdm.lock exists', () => {
      const result = runInTestDir('bash', fixture('pdm-project'), 'py_package_manager')
      expect(result.code).toBe(0)
      expect(result.stdout).toBe('pdm')
    })

    it('should return "pdm" when pyproject.toml has [tool.pdm] section', () => {
      const result = runInTestDir('bash', fixture('pdm-no-lock'), 'py_package_manager')
      expect(result.code).toBe(0)
      expect(result.stdout).toBe('pdm')
    })

    it('should return "hatch" when pyproject.toml has [tool.hatch] section', () => {
      const result = runInTestDir('bash', fixture('hatch-project'), 'py_package_manager')
      expect(result.code).toBe(0)
      expect(result.stdout).toBe('hatch')
    })

    it('should return "conda" when environment.yml exists', () => {
      const result = runInTestDir('bash', fixture('conda-project'), 'py_package_manager')
      expect(result.code).toBe(0)
      expect(result.stdout).toBe('conda')
    })

    it('should return "pip" when only requirements.txt exists', () => {
      const result = runInTestDir('bash', fixture('pip-project'), 'py_package_manager')
      expect(result.code).toBe(0)
      expect(result.stdout).toBe('pip')
    })

    it('should return "pip" when setup.py exists', () => {
      const result = runInTestDir('bash', fixture('pip-setup-project'), 'py_package_manager')
      expect(result.code).toBe(0)
      expect(result.stdout).toBe('pip')
    })

    it('should return empty when only pyproject.toml with [project] exists (no specific manager)', () => {
      const result = runInTestDir('bash', fixture('py-no-manager'), 'py_package_manager')
      expect(result.code).toBe(0)
      expect(result.stdout).toBe('')
    })

    it('should return 1 when not a Python project', () => {
      const result = runInTestDir('bash', fixture('non-python-project'), 'py_package_manager')
      expect(result.code).toBe(1)
    })

    it('should detect package manager from repo root when in subdirectory', () => {
      const subDir = join(dirs['py-pkg-mgr-subdir-test'], 'src', 'app')
      const result = runInTestDir('bash', subDir, 'py_package_manager')
      expect(result.code).toBe(0)
      expect(result.stdout).toBe('poetry')
    })

    it('should prioritize lock files (uv.lock over requirements.txt)', () => {
      const result = runInTestDir('bash', fixture('mixed-py-managers'), 'py_package_manager')
      expect(result.code).toBe(0)
      expect(result.stdout).toBe('uv')
    })
  })

  describe('get_pyproject_toml()', () => {
    it('should return content from pyproject.toml in cwd', () => {
      const result = runInTestDir('bash', fixture('pyproject-cwd'), 'get_pyproject_toml')
      expect(result.code).toBe(0)
      expect(result.stdout).toContain('[project]')
      expect(result.stdout).toContain('name = "test-pkg"')
    })

    it('should return content from repo root when in subdirectory', () => {
      const subDir = join(dirs['pyproject-repo-root'], 'src', 'app')
      const result = runInTestDir('bash', subDir, 'get_pyproject_toml')
      expect(result.code).toBe(0)
      expect(result.stdout).toContain('name = "root-pkg"')
    })

    it('should return 1 when no pyproject.toml exists', () => {
      const result = runInTestDir('bash', fixture('pyproject-empty'), 'get_pyproject_toml')
      expect(result.code).toBe(1)
    })

    it('should prefer cwd pyproject.toml over repo root', () => {
      const subDir = join(dirs['pyproject-prefer-cwd'], 'packages', 'app')
      const result = runInTestDir('bash', subDir, 'get_pyproject_toml')
      expect(result.code).toBe(0)
      expect(result.stdout).toContain('name = "sub-pkg"')
    })

    it('should handle special characters in pyproject.toml', () => {
      const result = runInTestDir('bash', fixture('pyproject-special'), 'get_pyproject_toml')
      expect(result.code).toBe(0)
      expect(result.stdout).toContain('description')
    })
  })

  describe('get_requirements_txt()', () => {
    it('should return content from requirements.txt in cwd', () => {
      const result = runInTestDir('bash', fixture('requirements-cwd'), 'get_requirements_txt')
      expect(result.code).toBe(0)
      expect(result.stdout).toContain('requests>=2.0.0')
      expect(result.stdout).toContain('click>=8.0.0')
    })

    it('should return content from repo root when in subdirectory', () => {
      const subDir = join(dirs['requirements-repo-root'], 'src')
      const result = runInTestDir('bash', subDir, 'get_requirements_txt')
      expect(result.code).toBe(0)
      expect(result.stdout).toContain('requests>=2.0.0')
    })

    it('should return 1 when no requirements.txt exists', () => {
      const result = runInTestDir('bash', fixture('requirements-empty'), 'get_requirements_txt')
      expect(result.code).toBe(1)
    })

    it('should prefer cwd requirements.txt over repo root', () => {
      const subDir = join(dirs['requirements-prefer-cwd'], 'packages', 'app')
      const result = runInTestDir('bash', subDir, 'get_requirements_txt')
      expect(result.code).toBe(0)
      expect(result.stdout).toContain('click')
      expect(result.stdout).not.toContain('requests')
    })
  })

  describe('has_dependency()', () => {
    it('should return 0 when dependency exists in PEP 621 format', () => {
      const result = runInTestDir('bash', fixture('has-dep-pep621'), 'has_dependency "requests"')
      expect(result.code).toBe(0)
    })

    it('should return 1 when dependency does not exist', () => {
      const result = runInTestDir('bash', fixture('no-dep-pep621'), 'has_dependency "flask"')
      expect(result.code).toBe(1)
    })

    it('should return 0 when dependency exists in Poetry format', () => {
      const result = runInTestDir('bash', fixture('has-dep-poetry'), 'has_dependency "requests"')
      expect(result.code).toBe(0)
    })

    it('should return 1 when dependency is in dev-dependencies, not dependencies', () => {
      const result = runInTestDir('bash', fixture('dep-not-in-poetry-deps'), 'has_dependency "pytest"')
      expect(result.code).toBe(1)
    })

    it('should return 0 when dependency exists in requirements.txt', () => {
      const result = runInTestDir('bash', fixture('has-dep-req'), 'has_dependency "requests"')
      expect(result.code).toBe(0)
    })

    it('should handle version specifiers in requirements.txt', () => {
      const result = runInTestDir('bash', fixture('has-dep-req-comments'), 'has_dependency "click"')
      expect(result.code).toBe(0)
    })

    it('should not match commented dependencies', () => {
      const result = runInTestDir('bash', fixture('has-dep-commented'), 'has_dependency "flask"')
      expect(result.code).toBe(1)
    })

    it('should error when no argument provided', () => {
      const result = runInTestDir('bash', fixture('dep-no-arg'), 'has_dependency')
      expect(result.code).not.toBe(0)
    })
  })

  describe('has_dev_dependency()', () => {
    it('should return 0 when dev dependency exists in PEP 621 optional-dependencies', () => {
      const result = runInTestDir('bash', fixture('has-devdep-pep621'), 'has_dev_dependency "pytest"')
      expect(result.code).toBe(0)
    })

    it('should check all optional-dependency groups', () => {
      const result = runInTestDir('bash', fixture('has-devdep-optional'), 'has_dev_dependency "pytest-cov"')
      expect(result.code).toBe(0)
    })

    it('should return 0 when dev dependency exists in Poetry format', () => {
      const result = runInTestDir('bash', fixture('has-devdep-poetry'), 'has_dev_dependency "pytest"')
      expect(result.code).toBe(0)
    })

    it('should return 1 when dependency is in dependencies, not dev-dependencies', () => {
      const result = runInTestDir('bash', fixture('devdep-wrong-section'), 'has_dev_dependency "requests"')
      expect(result.code).toBe(1)
    })

    it('should return 0 when dependency exists in requirements-dev.txt', () => {
      const result = runInTestDir('bash', fixture('has-devdep-reqdev'), 'has_dev_dependency "pytest"')
      expect(result.code).toBe(0)
    })

    it('should return 1 when dev dependency does not exist', () => {
      const result = runInTestDir('bash', fixture('no-devdep'), 'has_dev_dependency "flask"')
      expect(result.code).toBe(1)
    })

    it('should error when no argument provided', () => {
      const result = runInTestDir('bash', fixture('devdep-no-arg'), 'has_dev_dependency')
      expect(result.code).not.toBe(0)
    })
  })

  describe('has_dependency_anywhere()', () => {
    it('should return 0 when dependency is in project.dependencies', () => {
      const result = runInTestDir('bash', fixture('has-anywhere-deps'), 'has_dependency_anywhere "requests"')
      expect(result.code).toBe(0)
    })

    it('should return 0 when dependency is in optional-dependencies', () => {
      const result = runInTestDir('bash', fixture('has-anywhere-optional'), 'has_dependency_anywhere "pytest"')
      expect(result.code).toBe(0)
    })

    it('should return 0 when dependency is in requirements.txt', () => {
      const result = runInTestDir('bash', fixture('has-anywhere-req'), 'has_dependency_anywhere "click"')
      expect(result.code).toBe(0)
    })

    it('should return 0 when dependency is in requirements-dev.txt', () => {
      const result = runInTestDir('bash', fixture('has-anywhere-reqdev'), 'has_dependency_anywhere "pytest"')
      expect(result.code).toBe(0)
    })

    it('should return 1 when dependency does not exist anywhere', () => {
      const result = runInTestDir('bash', fixture('has-anywhere-none'), 'has_dependency_anywhere "flask"')
      expect(result.code).toBe(1)
    })
  })
})
