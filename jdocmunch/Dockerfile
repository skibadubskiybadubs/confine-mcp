# ============================================================
# confine-mcp / jdocmunch
# Sandboxed MCP server for token-efficient documentation retrieval
# Network: NONE  User: mcp (non-root)  Workspace: read-only
# ============================================================

# ── Stage 1: install from PyPI ───────────────────────────────
FROM python:3.12-slim AS builder
WORKDIR /build

# Install jdocmunch-mcp and all its dependencies
RUN pip install --no-cache-dir jdocmunch-mcp

# ── Stage 2: minimal runtime image ───────────────────────────
FROM python:3.12-slim

# Copy only the installed site-packages and the entry-point binary
COPY --from=builder /usr/local/lib/python3.12/site-packages \
                    /usr/local/lib/python3.12/site-packages
COPY --from=builder /usr/local/bin/jdocmunch-mcp \
                    /usr/local/bin/jdocmunch-mcp

# Hardening: non-root user with no login shell
# Create index and workspace directories before dropping privileges
RUN groupadd -r mcp \
 && useradd  -r -g mcp -d /home/mcp -s /sbin/nologin mcp \
 && mkdir -p /home/mcp/.doc-index /workspace \
 && chown -R mcp:mcp /home/mcp /workspace

USER mcp
WORKDIR /workspace

# Hardened environment:
#   DOC_INDEX_PATH          — persisted index lives in the named volume
#   PYTHONDONTWRITEBYTECODE — no .pyc files written in the container
#   PYTHONUNBUFFERED        — critical: MCP stdio requires unbuffered output
ENV DOC_INDEX_PATH=/home/mcp/.doc-index \
    PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1

# MCP servers communicate exclusively over stdin/stdout (JSON-RPC 2.0)
ENTRYPOINT ["jdocmunch-mcp"]
