import { describe, it, expect } from 'vitest'
import { isShellAvailable, runInShell, sourceScript } from "../helpers"

const shells = (['bash', 'zsh'] as const).filter(shell => isShellAvailable(shell))

const guest = { name: 'my-container', node: 'pve02', vmid: 101, type: 'lxc', status: 'running' }
const guestLookupEnvironment = {
    PVE_API_TOKEN: 'reader@pve!guest=test-secret',
    PROXMOX_HOST: 'offline.example',
    PROXMOX_FALLBACK: 'pve.example',
    PROXMOX_API_PORT: '8443',
    PVE_INVENTORY: JSON.stringify({ data: [
        { ...guest, name: 'my-container.example' },
        { ...guest, type: 'qemu', vmid: 102 },
    ] }),
    PVE_GUEST_CONFIG: JSON.stringify({ data: { net0: 'name=eth0,bridge=vmbr0,hwaddr=AA:BB:CC:DD:EE:FF' } }),
    PVE_VM_CONFIG: JSON.stringify({ data: { net0: 'virtio=AA:BB:CC:DD:EE:FF,bridge=vmbr0' } }),
}
const guestLookupSetup = `
    source ./utils/pve.sh
    is_lxc() { return 0; }
    hostname() { printf '%s\\n' my-container; }
    _pve_local_macs() { printf '%s\\n' aa:bb:cc:dd:ee:ff; }
    curl() {
        local header='' url=''
        while [[ $# -gt 0 ]]; do
            case "$1" in
                -H) header="$2"; shift ;;
                https://*) url="$1" ;;
            esac
            shift
        done
        [[ "$header" == 'Authorization: PVEAPIToken=reader@pve!guest=test-secret' ]] || return 22
        case "$url" in
            'https://pve.example:8443/api2/json/cluster/resources?type=vm') printf '%s\\n' "$PVE_INVENTORY" ;;
            'https://pve.example:8443/api2/json/nodes/pve02/lxc/101/config?current=1') printf '%s\\n' "$PVE_GUEST_CONFIG" ;;
            'https://pve.example:8443/api2/json/nodes/pve02/qemu/102/config?current=1') printf '%s\\n' "$PVE_VM_CONFIG" ;;
            *) return 22 ;;
        esac
    }
`

describe('Proxmox VE utilities - API Functions', () => {
    describe('whereami()', () => {
        it.each(shells)('locates a short LXC hostname via the fallback API in %s', shell => {
            const result = runInShell(shell, `${guestLookupSetup}
                whereami --quiet && whereami --json && printf 'shell still running\\n'
            `, { env: guestLookupEnvironment })

            expect(result.code, result.stderr).toBe(0)
            const [quiet, json, continuation] = result.stdout.split('\n')
            expect(quiet).toBe('pve02:101')
            expect(JSON.parse(json)).toEqual({ hostname: guest.name, node: guest.node, vmid: guest.vmid, type: guest.type })
            expect(continuation).toBe('shell still running')
        })

        it('rejects ambiguous hostnames and leaves the caller running', () => {
            const result = runInShell('bash', `${guestLookupSetup}
                whereami --quiet
                printf 'whereami returned %s\\n' "$?"
            `, { env: {
                ...guestLookupEnvironment,
                PVE_INVENTORY: JSON.stringify({ data: [guest, { ...guest, node: 'pve03', vmid: 103 }] }),
            } })

            expect(result.stdout).toBe('whereami returned 3')
            expect(result.stderr).toContain('Multiple Proxmox guests matched hostname my-container')
        })
    })

    describe('is_pve_lxc()', () => {
        it.each(shells)('checks the configured MAC for a running LXC in %s', shell => {
            const result = runInShell(shell, `${guestLookupSetup}\nis_pve_lxc`, { env: guestLookupEnvironment })

            expect(result).toMatchObject({ code: 0, stdout: '', stderr: '' })
        })

        it('rejects another LXC with the same hostname and a different MAC', () => {
            const result = runInShell('bash', `${guestLookupSetup}\nis_pve_lxc`, { env: {
                ...guestLookupEnvironment,
                PVE_GUEST_CONFIG: JSON.stringify({ data: { net0: 'name=eth0,hwaddr=00:11:22:33:44:55' } }),
            } })

            expect(result).toMatchObject({ code: 1, stdout: '', stderr: '' })
        })
    })

    describe('is_pve_vm()', () => {
        const vmSetup = `${guestLookupSetup}
            is_lxc() { return 1; }
            is_docker() { return 1; }
            is_kvm_vm() { return 0; }
            systemd-detect-virt() { return 1; }
        `

        it.each(shells)('matches a running QEMU guest and its NIC MAC in %s', shell => {
            const result = runInShell(shell, `${vmSetup}\nis_pve_vm`, { env: guestLookupEnvironment })

            expect(result).toMatchObject({ code: 0, stdout: '', stderr: '' })
        })

        it.each([
            ['model=virtio,macaddr=AA:BB:CC:DD:EE:FF,bridge=vmbr0', 0],
            ['virtio=00:11:22:33:44:55,bridge=vmbr0', 1],
        ])('checks the MAC in %s', (net0, code) => {
            const result = runInShell('bash', `${vmSetup}\nis_pve_vm`, { env: {
                ...guestLookupEnvironment,
                PVE_VM_CONFIG: JSON.stringify({ data: { net0 } }),
            } })

            expect(result).toMatchObject({ code, stdout: '', stderr: '' })
        })

        it('rejects an LXC even when the underlying machine is a matching QEMU guest', () => {
            const result = runInShell('bash', `${vmSetup}
                is_lxc() { return 0; }
                is_pve_vm
            `, { env: guestLookupEnvironment })

            expect(result).toMatchObject({ code: 1, stdout: '', stderr: '' })
        })
    })

    describe('has_pve_api_key()', () => {
        describe('environment variable checks', () => {
            it('should return success when PVE_API_KEY env var is set', () => {
                const api = sourceScript('./utils/pve.sh', {
                    env: { ...process.env, PVE_API_KEY: 'test-api-key-12345' }
                })('has_pve_api_key')()
                expect(api).toBeSuccessful()
            })

            it('should return success when PVE_API_KEY is non-empty', () => {
                const api = sourceScript('./utils/pve.sh', {
                    env: { ...process.env, PVE_API_KEY: 'any-value' }
                })('has_pve_api_key')()
                expect(api).toBeSuccessful()
            })

            it('should return failure when PVE_API_KEY is empty', () => {
                const api = sourceScript('./utils/pve.sh', {
                    env: { ...process.env, PVE_API_KEY: '' }
                })('has_pve_api_key')()
                expect(api).toFail()
            })

            it('should return failure when PVE_API_KEY is not set', () => {
                // Create env without PVE_API_KEY
                const envWithoutKey = { ...process.env }
                delete envWithoutKey.PVE_API_KEY

                const api = sourceScript('./utils/pve.sh', {
                    env: envWithoutKey
                })('has_pve_api_key')()
                expect(api).toFail()
            })
        })

        describe('behavior on non-container hosts', () => {
            it('should return failure on normal host without API key', () => {
                // On a normal (non-LXC, non-VM) host without env var
                const envWithoutKey = { ...process.env }
                delete envWithoutKey.PVE_API_KEY

                const api = sourceScript('./utils/pve.sh', {
                    env: envWithoutKey
                })('has_pve_api_key')()
                // Should fail because: no env var, not in LXC/VM
                expect(api).toFail()
            })
        })
    })

    describe('is_pve_container()', () => {
        describe('on non-container hosts', () => {
            it('should return failure when not in LXC or VM', () => {
                // On a standard macOS/Linux host (not a container)
                const api = sourceScript('./utils/pve.sh', {
                    env: { ...process.env, PVE_API_KEY: 'test-key' }
                })('is_pve_container')()
                // Should fail because host is not an LXC or VM
                expect(api).toFail()
            })

            it('should return failure even with API key when not in container', () => {
                const api = sourceScript('./utils/pve.sh', {
                    env: { ...process.env, PVE_API_KEY: 'any-key-value' }
                })('is_pve_container')()
                expect(api).toFail()
            })
        })
    })

    describe('pve_api_get()', () => {
        describe('parameter validation', () => {
            it('should require a path parameter', () => {
                const api = sourceScript('./utils/pve.sh', {
                    env: { ...process.env }
                })('pve_api_get')()
                expect(api).toFail()
                expect(api).toContainInStdErr('pve_api_get requires an API path')
            })
        })
    })

    describe('about_container()', () => {
        describe('on non-container hosts', () => {
            it('should return failure when not in LXC or VM', () => {
                const api = sourceScript('./utils/pve.sh', {
                    env: { ...process.env }
                })('about_container')()
                expect(api).toFail()
            })
        })
    })

    describe('script sanity', () => {
        it('should source without errors', () => {
            // Just source the script - should not fail
            const api = sourceScript('./utils/pve.sh')('true')()
            expect(api).toBeSuccessful()
        })

        it('should define expected functions', () => {
            const api = sourceScript('./utils/pve.sh', {
                env: { ...process.env }
            })('declare')('-F', 'has_pve_api_key')
            expect(api).toBeSuccessful()
        })

        it('should define is_pve_container function', () => {
            const api = sourceScript('./utils/pve.sh', {
                env: { ...process.env }
            })('declare')('-F', 'is_pve_container')
            expect(api).toBeSuccessful()
        })

        it('should define pve_api_get function', () => {
            const api = sourceScript('./utils/pve.sh', {
                env: { ...process.env }
            })('declare')('-F', 'pve_api_get')
            expect(api).toBeSuccessful()
        })

        it('should define get_proxmox_node function', () => {
            const api = sourceScript('./utils/pve.sh', {
                env: { ...process.env }
            })('declare')('-F', 'get_proxmox_node')
            expect(api).toBeSuccessful()
        })

        it('should define about_container function', () => {
            const api = sourceScript('./utils/pve.sh', {
                env: { ...process.env }
            })('declare')('-F', 'about_container')
            expect(api).toBeSuccessful()
        })
    })

    describe('exit code constants', () => {
        it('should define EXIT_OK as 0', () => {
            const api = sourceScript('./utils/pve.sh', {
                env: { ...process.env }
            })('echo')('$EXIT_OK')
            expect(api).toReturn('0')
        })

        it('should define EXIT_FALSE as 1', () => {
            const api = sourceScript('./utils/pve.sh', {
                env: { ...process.env }
            })('echo')('$EXIT_FALSE')
            expect(api).toReturn('1')
        })

        it('should define EXIT_API as 2', () => {
            const api = sourceScript('./utils/pve.sh', {
                env: { ...process.env }
            })('echo')('$EXIT_API')
            expect(api).toReturn('2')
        })

        it('should define EXIT_CONFIG as 1', () => {
            const api = sourceScript('./utils/pve.sh', {
                env: { ...process.env }
            })('echo')('$EXIT_CONFIG')
            expect(api).toReturn('1')
        })

        it('should define EXIT_NOTFOUND as 3', () => {
            const api = sourceScript('./utils/pve.sh', {
                env: { ...process.env }
            })('echo')('$EXIT_NOTFOUND')
            expect(api).toReturn('3')
        })
    })

    describe('configuration constants', () => {
        it('should set default PROXMOX_API_PORT to 8006', () => {
            const envWithoutPort = { ...process.env }
            delete envWithoutPort.PROXMOX_API_PORT

            const api = sourceScript('./utils/pve.sh', {
                env: envWithoutPort
            })('echo')('$PROXMOX_API_PORT')
            expect(api).toReturn('8006')
        })

        it('should respect custom PROXMOX_API_PORT', () => {
            const api = sourceScript('./utils/pve.sh', {
                env: { ...process.env, PROXMOX_API_PORT: '9999' }
            })('echo')('$PROXMOX_API_PORT')
            expect(api).toReturn('9999')
        })

        it('should set API_BASE to /api2/json/', () => {
            const api = sourceScript('./utils/pve.sh', {
                env: { ...process.env }
            })('echo')('$API_BASE')
            expect(api).toReturn('/api2/json/')
        })
    })
})
