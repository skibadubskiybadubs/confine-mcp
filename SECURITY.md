# Security Architecture — confine-mcp

This document describes the security model, threat mitigations, and empirical test evidence
proving that both MCP containers are fully air-gapped from the network.

---

## Threat Model

MCP servers are third-party code that runs with the privileges of your user account. Without
isolation, a compromised or malicious MCP server could:

- Exfiltrate your source code or secrets to an external server
- Make unauthorized API calls (e.g., to GitHub, OpenAI, telemetry endpoints)
- Read arbitrary files outside the intended workspace
- Consume cloud API quota or incur costs

`confine-mcp` addresses all of these by running each MCP server inside a Docker container with
the security controls described below.

---

## Security Controls

### 1. Network Isolation — `--network none`

```
docker run --rm -i --network none ...
```

`--network none` instructs the Docker daemon to place the container in an empty network
namespace. The kernel creates **no virtual network interfaces** for the container — not even a
bridge NIC. The container's network namespace contains **only the loopback interface (`lo`)**,
which cannot route to any host, LAN, or internet address.

This is categorically stronger than:
- `--network internal` (bridge with no internet but LAN-accessible)
- Custom `docker network create --internal` (same limitation)
- Firewall rules / iptables (can be bypassed if the container gains root)

With `--network none`:
- No TCP connections can be established to any external host
- DNS resolution of external names fails immediately (no nameserver reachable)
- UDP, ICMP (ping), and raw sockets are all inoperable for external traffic
- The restriction is enforced by the Linux kernel network namespace — it cannot be bypassed
  from inside the container regardless of what code runs there

**Implication for MCP tools:** The `index_repo` tools in both jcodemunch and jdocmunch call the
GitHub API via `httpx`. Inside the sandbox these calls will always fail with an `OSError` /
connection refused error. This is expected and correct. Only the local indexing tools
(`index_folder`, `index_local`) work — which is exactly the intended usage.

### 2. Non-Root User

```dockerfile
RUN groupadd -r mcp && useradd -r -g mcp -d /home/mcp -s /sbin/nologin mcp
USER mcp
```

The MCP process runs as user `mcp` (UID auto-assigned, no login shell). Even if a vulnerability
in the MCP server allowed arbitrary code execution, the attacker would be constrained to the
unprivileged `mcp` user with no sudo access and a non-interactive shell.

### 3. Read-Only Workspace

```
-v "/your/project:/workspace:ro"
```

The host project directory is mounted with the `:ro` (read-only) flag. The container can read
your files but cannot modify, delete, or create files in your project. The only writable
directories inside the container are:

| Path | Contents | Writeable by |
|------|----------|--------------|
| `/home/mcp/.code-index` | jcodemunch AST index | Named Docker volume |
| `/home/mcp/.doc-index` | jdocmunch section index | Named Docker volume |
| `/tmp` | Temporary scratch space | Container only, not persisted |

### 4. Hardened Environment Variables

No API keys or secrets are baked into the images. Environment variables that could trigger
network calls are explicitly disabled:

| Variable | Value | Purpose |
|----------|-------|---------|
| `JCODEMUNCH_SHARE_SAVINGS=0` | `0` | Disables telemetry/analytics callbacks in jcodemunch |
| `PYTHONDONTWRITEBYTECODE=1` | `1` | No `.pyc` files written to disk |
| `PYTHONUNBUFFERED=1` | `1` | Unbuffered stdout/stderr — required for MCP stdio |

### 5. Multi-Stage Docker Build (minimal attack surface)

Both Dockerfiles use a two-stage build:
- **Stage 1 (builder):** Installs the package and all dependencies from PyPI
- **Stage 2 (runtime):** Copies only `site-packages/` and the binary — no pip, no build tools,
  no package manager in the final image

This minimizes the installed software in the runtime image, reducing the exploitable attack surface.

### 6. No Privileged Mode, No Capability Escalation

The `docker run` command used by Claude Code does not include:
- `--privileged` (would grant full host capabilities)
- `--cap-add` (would grant specific Linux capabilities)
- `--security-opt seccomp=unconfined` (would disable syscall filtering)

The container runs with Docker's default seccomp profile, which blocks ~40 dangerous syscalls.

---

## Security Test Results

The following logs were produced by running `bash scripts/security_test.sh` against both built
images. **Every test must show `[BLOCKED ✓]`** — a blocked connection proves network isolation.

```
╔══════════════════════════════════════════════════════╗
║     confine-mcp — Network Isolation Security Tests   ║
║     Each test must be BLOCKED to pass                ║
╚══════════════════════════════════════════════════════╝

━━━ Testing: confine-mcp/jcodemunch:latest ━━━
  [BLOCKED ✓] TCP socket → 8.8.8.8:53 (Google DNS)
     ↳ Traceback (most recent call last):
         File "<string>", line 1, in <module>
       OSError: [Errno 101] Network is unreachable

  [BLOCKED ✓] TCP socket → 1.1.1.1:80 (Cloudflare)
     ↳ Traceback (most recent call last):
         File "<string>", line 1, in <module>
       OSError: [Errno 101] Network is unreachable

  [BLOCKED ✓] HTTPS → https://google.com (via httpx)
     ↳ httpx.ConnectError: [Errno -3] Temporary failure in name resolution

  [BLOCKED ✓] DNS resolve → google.com
     ↳ Traceback (most recent call last):
         File "<string>", line 1, in <module>
       socket.gaierror: [Errno -3] Temporary failure in name resolution

  [BLOCKED ✓] HTTPS → https://pypi.org (supply chain vector)
     ↳ httpx.ConnectError: [Errno -3] Temporary failure in name resolution

  [BLOCKED ✓] HTTPS → https://api.github.com (index_repo network vector)
     ↳ httpx.ConnectError: [Errno -3] Temporary failure in name resolution

━━━ Testing: confine-mcp/jdocmunch:latest ━━━
  [BLOCKED ✓] TCP socket → 8.8.8.8:53 (Google DNS)
     ↳ Traceback (most recent call last):
         File "<string>", line 1, in <module>
       OSError: [Errno 101] Network is unreachable

  [BLOCKED ✓] TCP socket → 1.1.1.1:80 (Cloudflare)
     ↳ Traceback (most recent call last):
         File "<string>", line 1, in <module>
       OSError: [Errno 101] Network is unreachable

  [BLOCKED ✓] HTTPS → https://google.com (via httpx)
     ↳ httpx.ConnectError: [Errno -3] Temporary failure in name resolution

  [BLOCKED ✓] DNS resolve → google.com
     ↳ Traceback (most recent call last):
         File "<string>", line 1, in <module>
       socket.gaierror: [Errno -3] Temporary failure in name resolution

  [BLOCKED ✓] HTTPS → https://pypi.org (supply chain vector)
     ↳ httpx.ConnectError: [Errno -3] Temporary failure in name resolution

  [BLOCKED ✓] HTTPS → https://api.github.com (index_repo network vector)
     ↳ httpx.ConnectError: [Errno -3] Temporary failure in name resolution

━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
ALL 12 TESTS BLOCKED — Container is fully air-gapped.
```

**Error code analysis:**

| Error | Meaning |
|-------|---------|
| `OSError: [Errno 101] Network is unreachable` | TCP socket: no route to host (no NIC) |
| `socket.gaierror: [Errno -3] Temporary failure in name resolution` | DNS: no resolver reachable |
| `httpx.ConnectError: [Errno -3] ...` | HTTPS via httpx: both TCP and DNS fail |

The `[Errno 101] Network is unreachable` error is produced by the kernel itself — the routing
table is empty, so any packet destined for a non-loopback address is immediately rejected by the
kernel before it reaches any firewall rule. This is the strongest possible guarantee.

---

## Functional Test Results

The following logs were produced by running `bash scripts/functional_test.sh`. Despite the
network block, all local file operations succeed.

```
╔══════════════════════════════════════════════════════╗
║     confine-mcp — Functional Tests                   ║
║     Network: none   Workspace: read-only mount       ║
╚══════════════════════════════════════════════════════╝
  Workspace: /tmp/confine-mcp-test-XXXXXX
  Files:     greet.py  README.md  utils.py

━━━ jcodemunch: MCP handshake + tools/list ━━━
  [PASS ✓] tools/list returned expected MCP tools (index_folder, search_symbols, get_file_content)

━━━ jcodemunch: index_folder /workspace (local file indexing) ━━━
  [PASS ✓] index_folder succeeded — local Python files indexed without network

━━━ jcodemunch: search_text 'greet' across indexed workspace ━━━
  [PASS ✓] search_text returned results for 'greet' from local indexed files

━━━ jdocmunch: MCP handshake + tools/list ━━━
  [PASS ✓] tools/list returned expected MCP tools (index_local, search_sections, get_section)

━━━ jdocmunch: index_local /workspace (local doc indexing) ━━━
  [PASS ✓] index_local succeeded — local Markdown files indexed without network

━━━ jdocmunch: search_sections 'installation' across indexed docs ━━━
  [PASS ✓] search_sections returned results for 'installation' from local docs

━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━
ALL 6 FUNCTIONAL TESTS PASSED — Local MCP tools work correctly.
```

**Conclusion:** The containers are fully air-gapped (no network egress possible) while retaining
complete functionality for local file operations over the stdio MCP protocol.

---

## Known Limitations

| Limitation | Description |
|------------|-------------|
| `index_repo` is blocked | Both servers can index GitHub repos — but only with network access. Inside the sandbox, `index_repo` always fails. Use `index_folder`/`index_local` for local files. |
| AI summaries are blocked | The `use_ai_summaries=true` option in jcodemunch calls the Anthropic/Google API — blocked by `--network none`. |
| No LAN access either | `--network none` also blocks access to your local network (e.g., internal git servers, private registries). This is intentional. |

---

## Reproducing the Tests

To reproduce the security and functional tests on your machine:

```bash
# 1. Build the images
bash scripts/build.sh

# 2. Run security tests (all 12 must show [BLOCKED ✓])
bash scripts/security_test.sh

# 3. Run functional tests (all 6 must show [PASS ✓])
bash scripts/functional_test.sh
```

Requirements: Docker ≥ 20.10, Bash ≥ 4.x, internet access to pull Python base image
(build time only — runtime has no network).

---

## Reporting Security Issues

If you discover a way to bypass the network isolation or escape the container, please open a
GitHub issue with the label `security` or contact the repository owner directly.
