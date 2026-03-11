# confine-mcp

**Sandboxed Docker containers for MCP servers — zero network access, security-first.**

`confine-mcp` wraps any [Model Context Protocol (MCP)](https://modelcontextprotocol.io/) server
inside a hardened Docker container with `--network none`. The MCP server gets full access to a
local folder you choose, but **cannot make any outbound network requests** — not to the internet,
not to your local network, not anywhere. Communication with Claude Code happens exclusively over
stdin/stdout (JSON-RPC 2.0), so no ports are exposed.

This repository ships two production-ready sandboxed MCP servers:

| Server | Purpose | Tools |
|--------|---------|-------|
| **jcodemunch** | Token-efficient source code exploration via tree-sitter AST | 12 tools |
| **jdocmunch** | Token-efficient documentation retrieval via section indexing | 10 tools |

---

## Architecture

```
┌─────────────────────────────────────────────────────────────────┐
│  Your Machine                                                   │
│                                                                 │
│  Claude Code ──────── stdin/stdout ────────► Docker container  │
│                                              ┌────────────────┐ │
│  /your/project ──── volume mount (ro) ──────►│  jcodemunch    │ │
│                                              │  or jdocmunch  │ │
│  named volume ──── volume mount (rw) ───────►│                │ │
│  (persistent index)                          │  network: none │ │
│                                              │  user: mcp     │ │
│                                              └────────────────┘ │
│                                                    │            │
│                                              ✗ 8.8.8.8         │
│                                              ✗ google.com      │
│                                              ✗ github.com      │
│                                              ✗ pypi.org        │
└─────────────────────────────────────────────────────────────────┘
```

**Key security properties:**
- `--network none` → kernel removes all network interfaces (only loopback `lo` remains)
- Non-root user `mcp` inside the container
- Workspace mounted read-only (`ro`)
- No API keys or secrets baked into the image
- Telemetry disabled via environment variables

---

## Prerequisites

- **Docker** ≥ 20.10 ([install guide](https://docs.docker.com/get-docker/))
- No Python, Node.js, or pip required on your host machine

---

## Quick Start

### Step 1 — Clone this repository

```bash
git clone https://github.com/skibadubskiybadubs/confine-mcp.git
cd confine-mcp
```

### Step 2 — Build the Docker images

```bash
bash scripts/build.sh
```

This builds two images: `confine-mcp/jcodemunch:latest` and `confine-mcp/jdocmunch:latest`.
It takes a few minutes the first time (downloads Python + packages). Subsequent builds are fast
thanks to Docker layer caching.

Expected output:
```
==> Building confine-mcp/jcodemunch:latest ...
[OK] confine-mcp/jcodemunch:latest built.
==> Building confine-mcp/jdocmunch:latest ...
[OK] confine-mcp/jdocmunch:latest built.
==> Built images:
  confine-mcp/jcodemunch:latest   312MB   2025-03-11 ...
  confine-mcp/jdocmunch:latest    298MB   2025-03-11 ...
[OK] All images built successfully.
```

### Step 3 — Configure Claude Code

Open (or create) the Claude Code config file:

| OS | File path |
|----|-----------|
| macOS | `~/Library/Application Support/Claude/claude_desktop_config.json` |
| Linux | `~/.config/claude/claude_desktop_config.json` |
| Windows | `%APPDATA%\Claude\claude_desktop_config.json` |

Add the following configuration, **replacing `/absolute/path/to/your/project`** with the real
path to the folder you want the MCP servers to read:

```json
{
  "mcpServers": {
    "jcodemunch": {
      "command": "docker",
      "args": [
        "run", "--rm", "-i",
        "--network", "none",
        "-v", "/absolute/path/to/your/project:/workspace:ro",
        "-v", "jcodemunch-index:/home/mcp/.code-index",
        "confine-mcp/jcodemunch:latest"
      ]
    },
    "jdocmunch": {
      "command": "docker",
      "args": [
        "run", "--rm", "-i",
        "--network", "none",
        "-v", "/absolute/path/to/your/project:/workspace:ro",
        "-v", "jdocmunch-index:/home/mcp/.doc-index",
        "confine-mcp/jdocmunch:latest"
      ]
    }
  }
}
```

**Restart Claude Code** after saving this file. You should see `jcodemunch` and `jdocmunch`
appear in the tools list.

---

## MCP Tools Reference

### jcodemunch — Code Exploration (12 tools)

jcodemunch parses your source code with tree-sitter, extracts functions/classes/symbols into a
local AST index, and lets Claude query it efficiently. The index is stored in the `jcodemunch-index`
Docker volume and persists across container restarts.

> **Note:** `index_repo` (which fetches from GitHub) will fail with a connection error inside
> the sandboxed container — by design. Use `index_folder` instead for local code.

| Tool | Description |
|------|-------------|
| `index_folder` | Index a local folder's source code. Use `/workspace` as the path. |
| `index_repo` | ⚠ GitHub URL indexing — **blocked** by `--network none` (by design) |
| `list_repos` | List all indexed repositories/folders |
| `get_file_tree` | File tree of an indexed repo, optionally filtered by path |
| `get_file_outline` | All symbols (functions, classes, methods) in a file |
| `get_symbol` | Full source code of a specific symbol |
| `get_symbols` | Batch-fetch multiple symbols in one call |
| `get_file_content` | Cached source for a file, optionally sliced to line range |
| `search_symbols` | Search symbols by name/kind across the indexed repo |
| `search_text` | Full-text search across indexed file contents |
| `get_repo_outline` | High-level overview: directories, languages, symbol counts |
| `invalidate_cache` | Delete the index for a folder — forces full re-index |

**Example usage in Claude Code:**
```
Index my project: index_folder /workspace
Find all functions named "parse": search_symbols /workspace query=parse kind=function
Show the authenticate() function: get_symbol /workspace symbol_id=...
```

### jdocmunch — Documentation Retrieval (10 tools)

jdocmunch indexes Markdown/RST/text files by heading hierarchy and lets Claude retrieve specific
sections without reading entire files. The index is stored in the `jdocmunch-index` Docker volume.

> **Note:** `index_repo` (which fetches from GitHub) will fail inside the container — by design.
> Use `index_local` for local documentation.

| Tool | Description |
|------|-------------|
| `index_local` | Index a local folder of `.md`/`.txt`/`.rst` files. Use `/workspace`. |
| `index_repo` | ⚠ GitHub URL indexing — **blocked** by `--network none` (by design) |
| `list_repos` | List all indexed documentation repositories |
| `get_toc` | Flat table of contents for an indexed repo |
| `get_toc_tree` | Nested/hierarchical table of contents |
| `get_document_outline` | Section hierarchy for a single document |
| `search_sections` | Weighted search across sections |
| `get_section` | Full content of a specific section (byte-precise) |
| `get_sections` | Batch content retrieval for multiple sections |
| `delete_index` | Remove the index for a repository |

**Example usage in Claude Code:**
```
Index my docs: index_local /workspace
Find the auth section: search_sections /workspace query=authentication
Get that section: get_section /workspace section_id=...
```

---

## Testing

### Security test (prove the network is blocked)

```bash
bash scripts/security_test.sh
```

This runs 12 tests (6 per image) that attempt TCP connections, HTTPS requests, and DNS lookups
from inside each container. All 12 must be blocked. See [SECURITY.md](SECURITY.md) for the
expected output.

### Functional test (prove local tools work)

```bash
bash scripts/functional_test.sh
```

Creates a temporary workspace with sample Python and Markdown files, mounts it into each
container, and exercises `index_folder`, `search_text`, `index_local`, and `search_sections`.

---

## Adding More MCP Servers

Adding any new Python MCP server follows the same pattern. Here's how:

### Step 1 — Create a new subfolder

```bash
mkdir my-new-mcp
```

### Step 2 — Write a Dockerfile (use this template)

```dockerfile
# my-new-mcp/Dockerfile
FROM python:3.12-slim AS builder
WORKDIR /build
RUN pip install --no-cache-dir <pypi-package-name>

FROM python:3.12-slim
COPY --from=builder /usr/local/lib/python3.12/site-packages \
                    /usr/local/lib/python3.12/site-packages
COPY --from=builder /usr/local/bin/<entry-point-name> \
                    /usr/local/bin/<entry-point-name>

RUN groupadd -r mcp \
 && useradd  -r -g mcp -d /home/mcp -s /sbin/nologin mcp \
 && mkdir -p /home/mcp/.index /workspace \
 && chown -R mcp:mcp /home/mcp /workspace

USER mcp
WORKDIR /workspace

ENV PYTHONUNBUFFERED=1 \
    PYTHONDONTWRITEBYTECODE=1

ENTRYPOINT ["<entry-point-name>"]
```

Replace:
- `<pypi-package-name>` — the package as listed on PyPI
- `<entry-point-name>` — the command name (check the package's `pyproject.toml` or `setup.py`)

### Step 3 — Build the new image

```bash
docker build -t confine-mcp/my-new-mcp:latest ./my-new-mcp
```

### Step 4 — Add to Claude Code config

```json
"my-new-mcp": {
  "command": "docker",
  "args": [
    "run", "--rm", "-i",
    "--network", "none",
    "-v", "/absolute/path/to/your/project:/workspace:ro",
    "-v", "my-new-mcp-index:/home/mcp/.index",
    "confine-mcp/my-new-mcp:latest"
  ]
}
```

That's it. The `--network none` flag ensures your new server is sandboxed automatically.

---

## FAQ

**Q: The `index_repo` tool shows a connection error. Is something broken?**
A: No — this is expected and correct. `index_repo` tries to fetch files from GitHub, which
requires network access. With `--network none` that's blocked by design. Use `index_folder`
(jcodemunch) or `index_local` (jdocmunch) to index local files instead.

**Q: Will the index be lost when the container restarts?**
A: No. The index is stored in Docker named volumes (`jcodemunch-index`, `jdocmunch-index`),
which persist independently of container lifecycle.

**Q: Can I mount a different folder for each conversation?**
A: Yes. Change the `-v "/your/path:/workspace:ro"` argument in the Claude Code config to point
to any folder. You'll need to re-run `index_folder`/`index_local` after changing the mount.

**Q: Is the workspace truly read-only?**
A: Yes. The `:ro` mount flag prevents the container from writing to your project files. The
only writable storage available to the container is the named index volume.

**Q: How do I update to a newer version of jcodemunch or jdocmunch?**
A: Rebuild the images:
```bash
docker rmi confine-mcp/jcodemunch:latest confine-mcp/jdocmunch:latest
bash scripts/build.sh
```

**Q: What Python version is used?**
A: Python 3.12 (slim variant). The `tree-sitter-language-pack` dependency requires native
compilation, which works on `python:3.12-slim` but not `python:3.12-alpine`.
