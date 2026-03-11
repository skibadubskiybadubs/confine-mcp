#!/usr/bin/env bash
# ============================================================
# confine-mcp/scripts/build.sh
# Builds both sandboxed MCP Docker images.
# ============================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(dirname "$SCRIPT_DIR")"

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; NC='\033[0m'

info()    { echo -e "${YELLOW}==>${NC} $*"; }
success() { echo -e "${GREEN}[OK]${NC} $*"; }
error()   { echo -e "${RED}[ERROR]${NC} $*" >&2; exit 1; }

# Verify Docker is available
command -v docker >/dev/null 2>&1 || error "Docker is not installed or not in PATH."

info "Building confine-mcp/jcodemunch:latest ..."
docker build \
  --tag confine-mcp/jcodemunch:latest \
  --label "confine-mcp.server=jcodemunch" \
  --label "confine-mcp.built=$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
  "$ROOT_DIR/jcodemunch"
success "confine-mcp/jcodemunch:latest built."

info "Building confine-mcp/jdocmunch:latest ..."
docker build \
  --tag confine-mcp/jdocmunch:latest \
  --label "confine-mcp.server=jdocmunch" \
  --label "confine-mcp.built=$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
  "$ROOT_DIR/jdocmunch"
success "confine-mcp/jdocmunch:latest built."

echo ""
info "Built images:"
docker images --filter "reference=confine-mcp/*" \
  --format "  {{.Repository}}:{{.Tag}}\t{{.Size}}\t{{.CreatedAt}}"

echo ""
success "All images built successfully. Run scripts/security_test.sh to verify isolation."
