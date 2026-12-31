import { describe, it, expect } from 'vitest'
import { existsSync } from 'node:fs'
import { enterSandbox } from './sandbox'

describe('enterSandbox()', () => {
  it('hides the host settings, then restores the environment and removes the home', () => {
    process.env.PVE_API_KEY = 'host-key'
    delete process.env.GIT_DIR
    const before = { ...process.env }

    const leave = enterSandbox()
    const home = process.env.HOME!
    expect(home).not.toBe(before.HOME)
    expect(existsSync(home)).toBe(true)
    expect(process.env.PVE_API_KEY).toBeUndefined()
    process.env.GIT_DIR = '/added/by/a/test'

    leave()
    expect({ ...process.env }).toEqual(before)
    expect(existsSync(home)).toBe(false)
    delete process.env.PVE_API_KEY
  })
})
