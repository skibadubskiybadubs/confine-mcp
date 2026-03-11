# ============================================================
# confine-mcp / jcodemunch
# Sandboxed MCP server for token-efficient code exploration
# Network: NONE  User: mcp (non-root)  Workspace: read-only
# ============================================================

# ── Stage 1: install from PyPI ───────────────────────────────
FROM python:3.12-slim AS builder
WORKDIR /build

# Install jcodemunch-mcp and all its dependencies
RUN pip install --no-cache-dir jcodemunch-mcp

# ── Stage 2: minimal runtime image ───────────────────────────
FROM python:3.12-slim

# Copy only the installed site-packages and the entry-point binary
COPY --from=builder /usr/local/lib/python3.12/site-packages \
                    /usr/local/lib/python3.12/site-packages
COPY --from=builder /usr/local/bin/jcodemunch-mcp \
                    /usr/local/bin/jcodemunch-mcp

# Hardening: non-root user with no login shell
# Create index and workspace directories before dropping privileges
RUN groupadd -r mcp \
 && useradd  -r -g mcp -d /home/mcp -s /sbin/nologin mcp \
 && mkdir -p /home/mcp/.code-index /workspace \
 && chown -R mcp:mcp /home/mcp /workspace

USER mcp
WORKDIR /workspace

# Hardened environment:
#   JCODEMUNCH_SHARE_SAVINGS=0  — disable telemetry/analytics callbacks
#   CODE_INDEX_PATH             — persisted index lives in the named volume
#   PYTHONDONTWRITEBYTECODE=1   — no .pyc files written in the container
#   PYTHONUNBUFFERED=1          — critical: MCP stdio requires unbuffered output
ENV JCODEMUNCH_SHARE_SAVINGS=0 \
    CODE_INDEX_PATH=/home/mcp/.code-index \
    PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1

# MCP servers communicate exclusively over stdin/stdout (JSON-RPC 2.0)
ENTRYPOINT ["jcodemunch-mcp"]
