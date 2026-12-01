# `whereami` host report

Status **Draft** · 2026-11-29

## Purpose

`whereami` describes the environment of the current shell. It aggregates the same granular probes available to shell callers and prints either a human-readable report or one JSON object. It is available after sourcing `adaptive.sh` in Bash or zsh on Linux, macOS, and Windows Git Bash, including on Proxmox hypervisors. The report takes no hostname argument and performs its probes only when called.

## Command line

| Invocation | Result |
| --- | --- |
| `whereami` | A `WhereAmI` heading followed by the primary environment and any applicable details. |
| `whereami -j` or `whereami --json` | One JSON object on stdout, followed by a newline. The format is identical in terminals and pipelines. |
| `whereami -q` or `whereami --quiet` | Retain the existing script-friendly `node:vmid` output for a verified Proxmox guest with both values known. Return a nonzero status with empty stdout when placement cannot be resolved. |
| `whereami -v` or `whereami --verbose` | Show probe diagnostics on stderr. Retain the Proxmox inventory listing on a successful query with no hostname match. Can be combined with JSON or quiet output. |
| `whereami -h` or `whereami --help` | Usage and options, without running probes. |

When both `--json` and `--quiet` are supplied, JSON takes precedence, as it does today. Text and JSON return `0` after producing a report, including when a probe can only supply partial data. Invalid arguments and failures to produce a report return `1` with a diagnostic on stderr. Quiet mode retains the existing failure codes for configuration or dependencies (`1`), failed API access (`2`), and missing or ambiguous placement (`3`). Existing callers that source `utils/pve.sh` or invoke `bash utils/pve.sh whereami` should reach the same command. The existing `--json` keys `node`, `vmid`, and `type` remain as compatibility aliases on reports with a resolved Proxmox guest placement. The legacy `type` values are `lxc` and `qemu`. [Existing command and exit codes](../../utils/pve.sh)

## Report by environment

Choose the primary report in this order: Kubernetes workload, Docker container, Proxmox node, LXC or VM guest, then the OS fallback. A Kubernetes workload can also have Docker runtime evidence. A Proxmox node can run inside a VM. Keep independently established facts in JSON and show an applicable secondary role in the text. A workload inside a VM or LXC does not inherit that enclosing guest's placement or VMID.

The examples below are Prose source. Each report begins with the `WhereAmI` heading.

### Proxmox guest with resolved placement

```markdown
**WhereAmI**

This host is an **LXC** _container_ running on the **pve02** node in the _homelab_ cluster.
```

For a VM, use “This host is a **VM** running on the …”. With a confirmed node and unavailable cluster name, end the sentence after the node. For a node known to be standalone, say “running on the standalone **pve02** Proxmox node.”

### Proxmox guest without an API token

```markdown
**WhereAmI**

This host is an **LXC** _container_ running on a Proxmox hypervisor (192.0.2.22).

- Set `PVE_API_TOKEN` in your shell or in `~/.config/pve/api-key.env` to see the node and cluster details.
```

Use the VM wording for a virtual machine and omit the parenthesized IP when no local source supplies it. Show the token hint only for a confirmed Proxmox guest with missing credentials. If a configured API cannot be reached, rejects the token, or cannot verify placement, report the available local facts and a short description of the failure. If only LXC or VM detection succeeds, report the guest type with the host platform undetermined.

### Proxmox node

```markdown
**WhereAmI**

This host is a Proxmox node in the **homelab** cluster.
```

Use “This host is a **standalone Proxmox node**.” when local state establishes a standalone installation, and “This host is a **Proxmox node**. Its cluster membership could not be determined.” when membership is unavailable. A Proxmox node report works without an API token.

### Kubernetes workload

```markdown
**WhereAmI**

This host is a **container** in the **production** Kubernetes cluster, running on the **worker-03** node.
```

The container runs inside a Pod and the node hosts that Pod. Include Pod name and namespace if available. Without a cluster name, use “This host is a **container** in a Kubernetes cluster.” Append the node when known.

### Docker container

```markdown
**WhereAmI**

This host is a **Docker** _container_.
```

Append “running on **build-01**” when trusted environment metadata identifies the Docker host. Report the runtime ID in JSON when it is available.

### No recognized container

```markdown
**WhereAmI**

This host is **not** a container (_or at least we can't detect that it is_). It is running Debian 12.

- This host is running as a Docker host.
```

Use the OS name alone when the version is unavailable and omit the OS sentence if identification fails. Keep the Docker bullet for a confirmed running local engine. If a local installation is confirmed and the daemon is stopped, use “This host has Docker installed but is not currently running it.” If the daemon's state is inaccessible, say “The local Docker engine status could not be determined.” A remote context or a client-only install does not trigger a Docker host bullet.

## JSON payload

The following Simplified Schema describes the JSON object. The three compatibility aliases `node`, `vmid`, and `type` are conditional. All other keys are emitted. When a detail is unavailable or inapplicable, its value is JSON `null`. Required booleans describe positive detections, so `false` also covers a probe that could not establish the condition. `container_type` uses the boolean `false` when no supported container was detected. `container_id` is a positive integer scoped to the relevant hypervisor or cluster. `container_runtime_id` carries an opaque string such as a Docker ID.

```yaml
$schema:
  is_container: boolean(required) -> A supported container or VM was detected
  container_type:
    - literal(false)
    - enum(lxc, vm, docker, kubernetes; required)
  is_proxmox: boolean(required) -> This environment is a Proxmox node or a verified direct Proxmox guest
  is_hypervisor: boolean(required) -> This host is itself detected as a hypervisor
  is_pve_hypervisor: boolean(required) -> This host is a Proxmox hypervisor node
  is_kubernetes_container: boolean(required) -> The current environment is a container inside a Kubernetes Pod
  is_docker_container: boolean(required) -> The current container has Docker runtime evidence
  container_id: ['number(required; integer; min(1))', 'null']
  container_runtime_id: [string(required), 'null']
  hostname: [string(required), 'null']
  os: [string(required), 'null']
  os_name: [string(required), 'null']
  os_version: [string(required), 'null']
  hypervisor_type: [string(required), 'null']
  proxmox_node: [string(required), 'null']
  proxmox_node_ip: [string(required), 'null']
  proxmox_cluster: [string(required), 'null']
  proxmox_cluster_status: ['enum(clustered, standalone, unknown; required)', 'null']
  proxmox_api_status: ['enum(missing_token, unavailable, denied, no_match, ambiguous, unverified, partial, ok; required)', 'null']
  kubernetes_cluster: [string(required), 'null']
  kubernetes_node: [string(required), 'null']
  kubernetes_namespace: [string(required), 'null']
  kubernetes_pod: [string(required), 'null']
  kubernetes_pod_uid: [string(required), 'null']
  docker_host: [string(required), 'null']
  is_docker_host: boolean(required) -> A Docker engine is confirmed running on this host
  docker_status: enum(running, stopped, unreachable, client_only, absent, unknown; required)
  node: string -> Proxmox compatibility alias of proxmox_node
  vmid: number(integer; min(1)) -> Proxmox compatibility alias of container_id
  type: enum(lxc, qemu) -> Proxmox guest type for compatibility
```

- `is_container` is true exactly when `container_type` is one of the four strings. Kubernetes takes precedence over Docker when both are detected. Docker and Kubernetes take precedence over VM evidence from an enclosing host.
- `is_pve_hypervisor` implies `is_hypervisor` and `is_proxmox`. `hypervisor_type` identifies a detected host role, for example `proxmox`. Being a VM guest alone does not establish that role.
- `os` is the OS family, such as `linux`, `macos`, or `windows`. `os_name` is the display name, such as `Debian`, `macOS`, or `Windows`. Treat placeholder probe results such as `unknown` as unavailable values.
- Proxmox fields describe the current node or the current guest's verified placement. `proxmox_cluster_status` is `unknown` for a confirmed Proxmox environment with unavailable membership and `null` when membership is inapplicable. `proxmox_api_status` is `null` when guest API enrichment is inapplicable, `missing_token` when a known guest lacks credentials, `partial` when placement is verified but requested cluster details are unavailable, and `ok` when placement and cluster membership are known. API error values describe an attempted lookup and can accompany local guest metadata.
- `kubernetes_pod_uid` identifies the Pod. It is distinct from the container's runtime ID. `docker_host` identifies the engine hosting the current Docker container when known. `docker_status` describes local engine detection and can be `unknown` when the evidence is insufficient to distinguish the other states. `is_docker_host` is true exactly when `docker_status` is `running`.

## Probe contracts

Implement reusable predicates and field getters in the existing detection, OS, and Proxmox modules. Each predicate should be silent and return a shell status. Each getter should emit its value on stdout or return nonzero when unavailable. Related details may share a read-only probe result within one `whereami` call so the aggregate issues each inventory or status request at most once per candidate endpoint. Text and JSON format the same collected facts. Optional probe failures should preserve the information already collected.

| Detail | Source and behavior |
| --- | --- |
| OS and hostname | Reuse `os`, `distro`, and `os_version`. Normalize their output in the OS helpers. Resolve the hostname independently so it is available in every environment. [OS utilities](../../utils/os.sh) |
| Local virtualization | Reuse `is_lxc`, `is_vm`, `is_kvm_vm`, and `is_pve_host`. Check workload evidence before using VM signals visible from an enclosing namespace. Add `is_hypervisor` and a kind getter based on positive evidence of a local host role. Proxmox is the initial supported kind. [Detection utilities](../../utils/detection.sh) |
| Proxmox guest identity | Expose a common `is_proxmox` predicate and reuse the verified guest lookup behind `is_pve_lxc` and `is_pve_vm`. With a token, require a unique running guest of the correct type and matching hostname and local interface MAC. Read node name and VMID from that entry. Obtain cluster name and node IP from read-only cluster status on the same cluster, with access as permitted. Try the configured `PROXMOX_HOST` and `PROXMOX_FALLBACK` in order, using the existing discovery defaults if neither is set, and give the lookups a bounded timeout. Reuse `get_pve_api_key` for `PVE_API_TOKEN`, `PVE_API_KEY`, and the existing per-user files. [Guest lookup](../../utils/pve.sh) · [Token and endpoint helpers](../../utils/proxmox-utils.sh) |
| Proxmox guest details without credentials | Accept provisioned guest-scoped metadata such as `PVE_GUEST_VMID`, `PVE_GUEST_NODE`, `PVE_GUEST_NODE_IP`, and `PVE_GUEST_CLUSTER` from the guest provisioning environment. This is a proposed input convention. Provisioning must keep placement metadata current after migration. Validate the values and require corroborating local LXC or VM evidence. Treat an unconfigured IP or ID as unknown. The default gateway and configured API endpoint can identify different machines from the actual hypervisor. Apply the same positive evidence rule to numeric IDs from other hypervisors. |
| Proxmox node and cluster | Use the existing host probe and read the local cluster name from `pvecm status` or the readable `/etc/pve/corosync.conf`. Read the local node identity independently. Confirm standalone status from local Proxmox state and preserve `unknown` if that state is inaccessible. [Proxmox VE Administration Guide](https://pve.proxmox.com/pve-docs/pve-admin-guide.pdf) |
| Kubernetes membership and identity | Add `is_kubernetes_container` based on in-Pod evidence such as the Kubernetes service environment together with the service-account mount, or workload metadata injected by the deployment. A configured `kubectl` context alone is insufficient. Use Downward API values for Pod name, namespace, UID, and node, with the service-account namespace file as a fallback. Use a deployment-provided cluster name when available, since the Downward API does not expose one. Proposed env inputs are `KUBERNETES_POD_NAME`, `KUBERNETES_POD_NAMESPACE`, `KUBERNETES_POD_UID`, `KUBERNETES_NODE_NAME`, and `KUBERNETES_CLUSTER_NAME`. [Downward API](https://kubernetes.io/docs/concepts/workloads/pods/downward-api/) · [In-Pod discovery](https://kubernetes.io/docs/tasks/run-application/access-api-from-pod/) |
| Docker container and engine | Reuse `is_docker_container` and `is_docker_host`. Add getters for a proven container runtime ID, host name when supplied by trusted metadata, and local engine status. Require positive local installation and service evidence for `stopped`. A socket with permission errors is `unreachable`. A working remote context or a host socket mounted inside a container is insufficient to establish that the current environment hosts the engine. [Detection utilities](../../utils/detection.sh) · [Docker CLI endpoints](https://docs.docker.com/reference/cli/docker/) |

Probes run read-only and noninteractively. They never install tools, prompt for credentials, update persistent cluster files, or print secret values. A missing optional probe dependency degrades the affected detail and leaves the aggregate report available, including JSON for a host without `jq` or `md`.

## Terminal formatting

- Use styled Prose output only when the caller is an interactive shell and stdout is a TTY. Render Prose constructs such as `**bold**`, `_italic_`, `<blue>color</blue>`, `<u>underline</u>`, and `<~>strikethrough</~>` with terminal SGR codes. Backtick spans use reverse video (SGR `7`) and restore the surrounding style when they end. [Adaptive Shell styles](../../utils/color.sh)
- Render every interactive hyperlink as a closed OSC 8 span with an underlined, browser-style blue label. Where a theme is known, choose a readable blue for its background. For example, a confirmed Proxmox node can link to its HTTPS UI when a verified UI address is available.
- In a noninteractive shell or with redirected stdout, emit plain words, punctuation, and bullets. Remove Prose markers, styling, and OSC 8 escapes. Render a link as `label (URL)` so the destination is available in captured output. JSON contains data values only, without terminal formatting escapes, under either mode.
- Treat interpolated probe values as text. Escape any Prose delimiters used by the renderer and discard terminal control characters from probe data before rendering. Use only validated HTTP(S) destinations for reported web interfaces, and serialize JSON strings with proper JSON escaping.

## Acceptance checks

- Run the command through normal startup and through the supported `utils/pve.sh` entry points in Bash and zsh, including on a Proxmox node. Cover the OS fallback on Linux, macOS, and Windows Git Bash.
- Cover both Proxmox guest types, with and without credentials. Exercise unavailable API, denied access, duplicate hostname, mismatched MAC, and partial cluster metadata. Check that an unrelated Linux guest with a matching hostname remains unclassified as Proxmox, and that credential-free reports use the local IP or VMID only when established.
- Cover clustered and standalone Proxmox nodes, unavailable local cluster status, generic LXC and VM, Kubernetes with or without injected metadata, a Kubernetes container with Docker runtime evidence, and a plain Docker container.
- Cover running, stopped, inaccessible, and remote-only Docker cases, including a mounted host socket. Check the Docker bullet and flags against the underlying evidence.
- Compare the text for an interactive TTY with the same report in a pipe. Assert OSC 8 delimiters, blue underline, reverse-video boundaries, and style restoration in the TTY. Assert no terminal escapes or Prose markers in plain output, with link destinations preserved.
- Parse JSON in both output modes. Check that `container_type` is boolean `false` for a non-container, numeric IDs are integers, unavailable details are `null`, and stdout contains one object even when an optional tool is missing or verbose diagnostics go to stderr. Check compatibility aliases and quiet output separately.
