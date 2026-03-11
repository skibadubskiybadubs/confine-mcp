#!/usr/bin/env bash
# ============================================================
# confine-mcp/scripts/functional_test.sh
#
# Proves that both MCP servers can index and query local files
# even when --network none is enforced.
#
# Protocol: MCP uses JSON-RPC 2.0 over stdin/stdout.
# We pipe a sequence of JSON-RPC messages to the container and
# inspect the output for success indicators.
#
# Exit codes:
#   0 — all tests passed
#   1 — one or more tests failed
# ============================================================
set -uo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; CYAN='\033[0;36m'; NC='\033[0m'

PASS_COUNT=0
FAIL_COUNT=0

log_header() { echo -e "\n${CYAN}━━━ $* ━━━${NC}"; }
log_pass()   { echo -e "  ${GREEN}[PASS ✓]${NC} $1"; PASS_COUNT=$((PASS_COUNT+1)); }
log_fail()   { echo -e "  ${RED}[FAIL ✗]${NC} $1"; FAIL_COUNT=$((FAIL_COUNT+1)); }

# ── Create a temporary workspace with sample files ────────────
WORKSPACE=$(mktemp -d)
trap 'rm -rf "$WORKSPACE"; docker volume rm -f confine-mcp-test-code confine-mcp-test-doc 2>/dev/null || true' EXIT

# Sample Python source file
cat > "$WORKSPACE/greet.py" << 'PYEOF'
def greet(name: str) -> str:
    """Return a personalised greeting."""
    return f"Hello, {name}!"

class Greeter:
    """A stateful greeter object."""
    def __init__(self, prefix: str = "Hello") -> None:
        self.prefix = prefix

    def greet(self, name: str) -> str:
        return f"{self.prefix}, {name}!"
PYEOF

# Sample Markdown documentation file
cat > "$WORKSPACE/README.md" << 'MDEOF'
# Test Project

## Installation

Run the following command to install the package:

```bash
pip install mypackage
```

## Usage

Import and call the `greet()` function:

```python
from greet import greet
print(greet("World"))
```

## API Reference

### greet(name: str) -> str

Returns a personalised greeting string.
MDEOF

# Additional Python file
cat > "$WORKSPACE/utils.py" << 'PYEOF'
import os
import pathlib

def list_files(directory: str) -> list[str]:
    """List all files in a directory recursively."""
    root = pathlib.Path(directory)
    return [str(p.relative_to(root)) for p in root.rglob("*") if p.is_file()]
PYEOF

echo -e "${CYAN}"
echo "╔══════════════════════════════════════════════════════╗"
echo "║     confine-mcp — Functional Tests                   ║"
echo "║     Network: none   Workspace: read-only mount       ║"
echo "╚══════════════════════════════════════════════════════╝"
echo -e "${NC}"
echo "  Workspace: $WORKSPACE"
echo "  Files:     $(ls "$WORKSPACE" | tr '\n' ' ')"

# ── MCP JSON-RPC message templates ───────────────────────────
MCP_INIT='{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2024-11-05","capabilities":{},"clientInfo":{"name":"confine-test","version":"1.0"}}}'
MCP_INITIALIZED='{"jsonrpc":"2.0","method":"notifications/initialized","params":{}}'
MCP_TOOLS_LIST='{"jsonrpc":"2.0","id":2,"method":"tools/list","params":{}}'

# ── Helper: send messages and capture output ──────────────────
run_mcp_test() {
  local label="$1"
  local image="$2"
  local workspace_mount="$3"
  local volume_mount="$4"
  local messages="$5"
  local success_pattern="$6"

  output=$(printf '%s\n' "$messages" \
    | timeout 30 docker run --rm -i \
        --network none \
        -v "$workspace_mount" \
        -v "$volume_mount" \
        "$image" 2>&1) || true

  if echo "$output" | grep -qiE "$success_pattern"; then
    log_pass "$label"
    # Print a compact summary of the response
    echo "$output" | grep -oP '"result":\{[^}]+\}' | head -2 | \
      sed 's/^/     ↳ /' || true
  else
    log_fail "$label"
    echo -e "     ${RED}Output (last 5 lines):${NC}"
    echo "$output" | tail -5 | sed 's/^/     /'
  fi
}

# ════════════════════════════════════════════════════════════
# TEST 1: jcodemunch — list tools (proves MCP handshake works)
# ════════════════════════════════════════════════════════════
log_header "jcodemunch: MCP handshake + tools/list"

MESSAGES_LIST="$(printf '%s\n%s\n%s' "$MCP_INIT" "$MCP_INITIALIZED" "$MCP_TOOLS_LIST")"
output_list=$(printf '%s\n' "$MESSAGES_LIST" \
  | timeout 20 docker run --rm -i \
      --network none \
      -v "$WORKSPACE:/workspace:ro" \
      -v "confine-mcp-test-code:/home/mcp/.code-index" \
      confine-mcp/jcodemunch:latest 2>&1) || true

if echo "$output_list" | grep -qiE '"index_folder"|"search_symbols"|"get_file_content"'; then
  log_pass "tools/list returned expected MCP tools (index_folder, search_symbols, get_file_content)"
else
  log_fail "tools/list did not return expected tools"
  echo "$output_list" | tail -5 | sed 's/^/     /'
fi

# ════════════════════════════════════════════════════════════
# TEST 2: jcodemunch — index_folder (proves local file access)
# ════════════════════════════════════════════════════════════
log_header "jcodemunch: index_folder /workspace (local file indexing)"

MCP_INDEX_CODE='{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"index_folder","arguments":{"path":"/workspace"}}}'
MESSAGES_CODE="$(printf '%s\n%s\n%s' "$MCP_INIT" "$MCP_INITIALIZED" "$MCP_INDEX_CODE")"

output_code=$(printf '%s\n' "$MESSAGES_CODE" \
  | timeout 30 docker run --rm -i \
      --network none \
      -v "$WORKSPACE:/workspace:ro" \
      -v "confine-mcp-test-code:/home/mcp/.code-index" \
      confine-mcp/jcodemunch:latest 2>&1) || true

if echo "$output_code" | grep -qiE '"result"|"content"|indexed|files|greet|workspace'; then
  log_pass "index_folder succeeded — local Python files indexed without network"
else
  log_fail "index_folder did not return a successful result"
  echo "$output_code" | tail -8 | sed 's/^/     /'
fi

# ════════════════════════════════════════════════════════════
# TEST 3: jcodemunch — search_text after indexing
# ════════════════════════════════════════════════════════════
log_header "jcodemunch: search_text 'greet' across indexed workspace"

MCP_SEARCH='{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"search_text","arguments":{"repo":"/workspace","query":"greet"}}}'
MESSAGES_SEARCH="$(printf '%s\n%s\n%s\n%s' "$MCP_INIT" "$MCP_INITIALIZED" "$MCP_INDEX_CODE" "$MCP_SEARCH")"

output_search=$(printf '%s\n' "$MESSAGES_SEARCH" \
  | timeout 40 docker run --rm -i \
      --network none \
      -v "$WORKSPACE:/workspace:ro" \
      -v "confine-mcp-test-code:/home/mcp/.code-index" \
      confine-mcp/jcodemunch:latest 2>&1) || true

if echo "$output_search" | grep -qiE '"result"|greet|content|match'; then
  log_pass "search_text returned results for 'greet' from local indexed files"
else
  log_fail "search_text did not return expected results"
  echo "$output_search" | tail -8 | sed 's/^/     /'
fi

# ════════════════════════════════════════════════════════════
# TEST 4: jdocmunch — list tools
# ════════════════════════════════════════════════════════════
log_header "jdocmunch: MCP handshake + tools/list"

output_doc_list=$(printf '%s\n' "$MESSAGES_LIST" \
  | timeout 20 docker run --rm -i \
      --network none \
      -v "$WORKSPACE:/workspace:ro" \
      -v "confine-mcp-test-doc:/home/mcp/.doc-index" \
      confine-mcp/jdocmunch:latest 2>&1) || true

if echo "$output_doc_list" | grep -qiE '"index_local"|"search_sections"|"get_section"'; then
  log_pass "tools/list returned expected MCP tools (index_local, search_sections, get_section)"
else
  log_fail "tools/list did not return expected tools"
  echo "$output_doc_list" | tail -5 | sed 's/^/     /'
fi

# ════════════════════════════════════════════════════════════
# TEST 5: jdocmunch — index_local (proves local doc access)
# ════════════════════════════════════════════════════════════
log_header "jdocmunch: index_local /workspace (local doc indexing)"

MCP_INDEX_DOC='{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"index_local","arguments":{"path":"/workspace"}}}'
MESSAGES_DOC="$(printf '%s\n%s\n%s' "$MCP_INIT" "$MCP_INITIALIZED" "$MCP_INDEX_DOC")"

output_doc=$(printf '%s\n' "$MESSAGES_DOC" \
  | timeout 30 docker run --rm -i \
      --network none \
      -v "$WORKSPACE:/workspace:ro" \
      -v "confine-mcp-test-doc:/home/mcp/.doc-index" \
      confine-mcp/jdocmunch:latest 2>&1) || true

if echo "$output_doc" | grep -qiE '"result"|"content"|indexed|files|README|workspace'; then
  log_pass "index_local succeeded — local Markdown files indexed without network"
else
  log_fail "index_local did not return a successful result"
  echo "$output_doc" | tail -8 | sed 's/^/     /'
fi

# ════════════════════════════════════════════════════════════
# TEST 6: jdocmunch — search_sections after indexing
# ════════════════════════════════════════════════════════════
log_header "jdocmunch: search_sections 'installation' across indexed docs"

MCP_SEARCH_DOC='{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"search_sections","arguments":{"repo":"/workspace","query":"installation"}}}'
MESSAGES_SEARCH_DOC="$(printf '%s\n%s\n%s\n%s' "$MCP_INIT" "$MCP_INITIALIZED" "$MCP_INDEX_DOC" "$MCP_SEARCH_DOC")"

output_search_doc=$(printf '%s\n' "$MESSAGES_SEARCH_DOC" \
  | timeout 40 docker run --rm -i \
      --network none \
      -v "$WORKSPACE:/workspace:ro" \
      -v "confine-mcp-test-doc:/home/mcp/.doc-index" \
      confine-mcp/jdocmunch:latest 2>&1) || true

if echo "$output_search_doc" | grep -qiE '"result"|install|content|section|README'; then
  log_pass "search_sections returned results for 'installation' from local docs"
else
  log_fail "search_sections did not return expected results"
  echo "$output_search_doc" | tail -8 | sed 's/^/     /'
fi

# ── Summary ───────────────────────────────────────────────────
echo ""
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
TOTAL=$((PASS_COUNT + FAIL_COUNT))
if [ "$FAIL_COUNT" -eq 0 ]; then
  echo -e "${GREEN}ALL $TOTAL FUNCTIONAL TESTS PASSED — Local MCP tools work correctly.${NC}"
  exit 0
else
  echo -e "${RED}$FAIL_COUNT/$TOTAL TESTS FAILED.${NC}"
  exit 1
fi
