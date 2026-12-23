import { describe, it, expect } from 'vitest'
import { isWSL } from "../helpers"
import { fixture, runInTestDir } from '../helpers/lang-py'

// Skip on WSL: These tests require yq which may not be reliably installable on WSL
// in GitHub Actions. The ensure_install() in lang-py.sh calls exit 1 if yq
// installation fails, causing all tests to fail with exit code 1.
describe.skipIf(isWSL)("lang-py", { concurrent: true }, () => {
  describe('packages_not_installed()', () => {
    describe('basic functionality', () => {
      it('should return packages not in any dependency section', () => {
        const result = runInTestDir('bash', fixture('pkgs-not-installed-basic'), 'packages_not_installed "requests" "flask" "pytest"')
        expect(result.code).toBe(0)
        expect(result.stdout).toBe('flask')
      })

      it('should return empty when all packages are installed', () => {
        const result = runInTestDir('bash', fixture('pkgs-all-installed'), 'packages_not_installed "requests" "click" "pytest"')
        expect(result.code).toBe(0)
        expect(result.stdout).toBe('')
      })

      it('should return all packages when none are installed', () => {
        const result = runInTestDir('bash', fixture('pkgs-none-installed'), 'packages_not_installed "flask" "django"')
        expect(result.code).toBe(0)
        expect(result.stdout).toContain('flask')
        expect(result.stdout).toContain('django')
      })
    })

    describe('dependency section coverage', () => {
      it('should filter out packages in project.dependencies', () => {
        const result = runInTestDir('bash', fixture('pkgs-in-deps'), 'packages_not_installed "requests" "flask"')
        expect(result.code).toBe(0)
        expect(result.stdout).toBe('flask')
      })

      it('should filter out packages in optional-dependencies', () => {
        const result = runInTestDir('bash', fixture('pkgs-in-optional'), 'packages_not_installed "pytest" "flask"')
        expect(result.code).toBe(0)
        expect(result.stdout).toBe('flask')
      })

      it('should filter out packages in requirements.txt', () => {
        const result = runInTestDir('bash', fixture('pkgs-in-req'), 'packages_not_installed "requests" "flask"')
        expect(result.code).toBe(0)
        expect(result.stdout).toBe('flask')
      })

      it('should filter out packages in requirements-dev.txt', () => {
        const result = runInTestDir('bash', fixture('pkgs-in-reqdev'), 'packages_not_installed "pytest" "flask"')
        expect(result.code).toBe(0)
        expect(result.stdout).toBe('flask')
      })

      it('should handle packages mixed across all sections', () => {
        const result = runInTestDir('bash', fixture('pkgs-mixed-sections'), 'packages_not_installed "requests" "pytest" "black" "flask"')
        expect(result.code).toBe(0)
        expect(result.stdout).toBe('flask')
      })

      it('should handle Poetry format dependencies', () => {
        const result = runInTestDir('bash', fixture('pkgs-poetry'), 'packages_not_installed "requests" "pytest" "flask"')
        expect(result.code).toBe(0)
        expect(result.stdout).toBe('flask')
      })
    })

    describe('input handling', () => {
      it('should handle single package argument', () => {
        const result = runInTestDir('bash', fixture('pkgs-single-arg'), 'packages_not_installed "flask"')
        expect(result.code).toBe(0)
        expect(result.stdout).toBe('flask')
      })

      it('should handle multiple package arguments', () => {
        const result = runInTestDir('bash', fixture('pkgs-multi-args'), 'packages_not_installed "flask" "django" "fastapi"')
        expect(result.code).toBe(0)
        expect(result.stdout).toContain('flask')
        expect(result.stdout).toContain('django')
        expect(result.stdout).toContain('fastapi')
      })

      it('should handle pass-by-reference (array name) and modify in-place', () => {
        const result = runInTestDir('bash', fixture('pkgs-by-ref'), `
          packages=("requests" "flask")
          packages_not_installed packages
          echo "\${packages[@]}"
        `)
        expect(result.code).toBe(0)
        expect(result.stdout).toBe('flask')
      })

      it('should return empty output for empty input', () => {
        const result = runInTestDir('bash', fixture('pkgs-empty-input'), 'packages_not_installed')
        expect(result.code).toBe(0)
        expect(result.stdout).toBe('')
      })
    })

    describe('edge cases', () => {
      it('should handle packages with version specifiers in dependencies', () => {
        const result = runInTestDir('bash', fixture('pkgs-version-spec'), 'packages_not_installed "requests" "click" "flask"')
        expect(result.code).toBe(0)
        expect(result.stdout).toBe('flask')
      })

      it('should handle no pyproject.toml or requirements.txt files', () => {
        const result = runInTestDir('bash', fixture('pkgs-no-files'), 'packages_not_installed "flask"')
        expect(result.code).toBe(0)
        expect(result.stdout).toBe('flask')
      })

      it('should handle pyproject.toml with no dependency sections', () => {
        const result = runInTestDir('bash', fixture('pkgs-no-dep-sections'), 'packages_not_installed "flask"')
        expect(result.code).toBe(0)
        expect(result.stdout).toBe('flask')
      })
    })

    describe('output format', () => {
      it('should preserve input order in output', () => {
        const result = runInTestDir('bash', fixture('pkgs-order'), 'packages_not_installed "flask" "django" "zipp"')
        expect(result.code).toBe(0)
        const lines = result.stdout.split('\n').filter(l => l)
        expect(lines).toEqual(['flask', 'django'])
      })
    })
  })
})
