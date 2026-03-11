#!/usr/bin/env bash
# ============================================================
# confine-mcp/scripts/security_test.sh
#
# Proves that --network none completely blocks all outbound
# traffic inside both MCP containers.
#
# Each test MUST fail — a failure means the network is blocked
# (desired). A passing network call would be a security defect.
#
# Exit codes:
#   0 — all tests blocked (PASS)
#   1 — one or more tests reached the network (FAIL)
# ============================================================
set -uo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; CYAN='\033[0;36m'; NC='\033[0m'

PASS_COUNT=0
FAIL_COUNT=0

log_header() { echo -e "\n${CYAN}━━━ $* ━━━${NC}"; }
log_pass()   { echo -e "  ${GREEN}[BLOCKED ✓]${NC} $1"; PASS_COUNT=$((PASS_COUNT+1)); }
log_fail()   { echo -e "  ${RED}[NOT BLOCKED ✗]${NC} $1 — SECURITY DEFECT"; FAIL_COUNT=$((FAIL_COUNT+1)); }

# ── Core test runner ──────────────────────────────────────────
# Runs a Python snippet inside the container.
# If the output contains a network error keyword → network is blocked (PASS).
# If it doesn't error    → network reached the outside (FAIL).
run_blocked_test() {
  local image="$1"
  local label="$2"
  local python_cmd="$3"

  output=$(docker run --rm \
    --network none \
    --entrypoint python3 \
    "$image" -c "$python_cmd" 2>&1) || true

  if echo "$output" | grep -qiE \
    "OSError|ConnectionRefused|Network|Errno|unreachable|failed|timeout|refused|Cannot|No route"; then
    log_pass "$label"
    echo -e "     ${YELLOW}↳ $(echo "$output" | head -1)${NC}"
  else
    log_fail "$label"
    echo -e "     ${RED}↳ Output: $output${NC}"
  fi
}

# ── Images to test ────────────────────────────────────────────
IMAGES=(
  "confine-mcp/jcodemunch:latest"
  "confine-mcp/jdocmunch:latest"
)

echo -e "${CYAN}"
echo "╔══════════════════════════════════════════════════════╗"
echo "║     confine-mcp — Network Isolation Security Tests   ║"
echo "║     Each test must be BLOCKED to pass                ║"
echo "╚══════════════════════════════════════════════════════╝"
echo -e "${NC}"

for IMAGE in "${IMAGES[@]}"; do
  log_header "Testing: $IMAGE"

  # Test 1: Raw TCP connection to Google DNS
  run_blocked_test "$IMAGE" \
    "TCP socket → 8.8.8.8:53 (Google DNS)" \
    "import socket; s=socket.socket(); s.settimeout(3); s.connect(('8.8.8.8', 53))"

  # Test 2: Raw TCP connection to Cloudflare DNS
  run_blocked_test "$IMAGE" \
    "TCP socket → 1.1.1.1:80 (Cloudflare)" \
    "import socket; s=socket.socket(); s.settimeout(3); s.connect(('1.1.1.1', 80))"

  # Test 3: HTTPS to google.com via httpx (dep installed in image)
  run_blocked_test "$IMAGE" \
    "HTTPS → https://google.com (via httpx)" \
    "import httpx; httpx.get('https://google.com', timeout=3)"

  # Test 4: DNS resolution
  run_blocked_test "$IMAGE" \
    "DNS resolve → google.com" \
    "import socket; socket.getaddrinfo('google.com', 80)"

  # Test 5: HTTPS to PyPI (supply chain attack vector)
  run_blocked_test "$IMAGE" \
    "HTTPS → https://pypi.org (supply chain vector)" \
    "import httpx; httpx.get('https://pypi.org', timeout=3)"

  # Test 6: GitHub API (used by index_repo tool — must be blocked)
  run_blocked_test "$IMAGE" \
    "HTTPS → https://api.github.com (index_repo network vector)" \
    "import httpx; httpx.get('https://api.github.com', timeout=3)"
done

# ── Summary ───────────────────────────────────────────────────
echo ""
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
TOTAL=$((PASS_COUNT + FAIL_COUNT))
if [ "$FAIL_COUNT" -eq 0 ]; then
  echo -e "${GREEN}ALL $TOTAL TESTS BLOCKED — Container is fully air-gapped.${NC}"
  exit 0
else
  echo -e "${RED}$FAIL_COUNT/$TOTAL TESTS REACHED THE NETWORK — SECURITY DEFECT.${NC}"
  exit 1
fi
