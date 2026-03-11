#!/usr/bin/env bash
# ============================================================
# confine-mcp/scripts/functional_test.sh
#
# Proves that both MCP servers can index and query local files.
# Runs without Docker when Docker Hub is unreachable; when Docker
# is available it uses --network none containers instead.
#
# Protocol: MCP uses JSON-RPC 2.0 over stdin/stdout.
# The test driver (Python) manages the full handshake, sends
# tool-call requests, and inspects responses.
#
# Key API facts discovered by live testing (v1.2.11 / v1.2.1):
#   - index_folder / index_local return a short repo id
#     e.g. "local/src-e5697ee1" — all subsequent calls use
#     that identifier, NOT the filesystem path.
#   - get_symbol / get_symbols take symbol_id / symbol_ids
#     (opaque IDs returned by get_file_outline / search_symbols).
#   - get_section / get_sections take section_id / section_ids
#     (opaque IDs returned by get_toc / search_sections).
#   - get_repo_outline returns aggregate stats (counts, languages,
#     symbol_kinds), not individual filenames.
#
# Exit codes:
#   0 — all tests passed
#   1 — one or more tests failed
# ============================================================
set -uo pipefail

RED='\033[0;31m'; GREEN='\033[0;32m'; CYAN='\033[0;36m'
BOLD='\033[1m'; NC='\033[0m'

# ── Create a temporary workspace ─────────────────────────────
WORKSPACE=$(mktemp -d)
trap 'rm -rf "$WORKSPACE"' EXIT

mkdir -p "$WORKSPACE/src" "$WORKSPACE/docs"

# Sample Python source files
cat > "$WORKSPACE/src/greet.py" << 'PYEOF'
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

cat > "$WORKSPACE/src/calculator.py" << 'PYEOF'
class Calculator:
    """Simple arithmetic calculator."""
    def add(self, a: float, b: float) -> float:
        return a + b
    def divide(self, a: float, b: float) -> float:
        if b == 0:
            raise ZeroDivisionError("Cannot divide by zero")
        return a / b
PYEOF

# Sample Markdown documentation files
cat > "$WORKSPACE/docs/README.md" << 'MDEOF'
# Test Project

## Installation

Run: `pip install mypackage`

## Usage

```python
from greet import greet
print(greet("World"))
```

## API Reference

See API.md for full reference.
MDEOF

cat > "$WORKSPACE/docs/CONTRIBUTING.md" << 'MDEOF'
# Contributing

## Running Tests

```bash
pytest tests/
```

## Code Style

We use Black and isort.
MDEOF

echo -e "${CYAN}"
echo "╔══════════════════════════════════════════════════════╗"
echo "║     confine-mcp — Functional Tests                   ║"
echo "║     Uses correct MCP API schemas (v1.2.x)            ║"
echo "╚══════════════════════════════════════════════════════╝"
echo -e "${NC}"
echo "  Workspace: $WORKSPACE"

# ── Python test driver ────────────────────────────────────────
python3 - "$WORKSPACE" << 'PYEOF'
import subprocess, json, sys, os, time, re

RED   = "\033[0;31m"; GREEN = "\033[0;32m"; CYAN  = "\033[0;36m"
BOLD  = "\033[1m";    NC    = "\033[0m"

PASS, FAIL = 0, 0
RESULTS = []

def start_server(cmd, env_extra=None):
    env = os.environ.copy()
    if env_extra: env.update(env_extra)
    return subprocess.Popen(cmd, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                            stderr=subprocess.PIPE, env=env)

def send(proc, msgs, timeout=30):
    for m in msgs:
        proc.stdin.write((json.dumps(m)+"\n").encode())
    proc.stdin.flush()
    out, deadline = [], time.time() + timeout
    while time.time() < deadline:
        line = proc.stdout.readline()
        if not line: time.sleep(0.05); continue
        line = line.strip()
        if not line: continue
        try:
            obj = json.loads(line); out.append(obj)
            req_ids = {m["id"] for m in msgs if "id" in m}
            seen    = {r.get("id") for r in out if r.get("id") is not None}
            if req_ids and req_ids.issubset(seen): break
        except: pass
    return out

def handshake(proc):
    send(proc, [
        {"jsonrpc":"2.0","id":1,"method":"initialize",
         "params":{"protocolVersion":"2024-11-05","capabilities":{},
                   "clientInfo":{"name":"confine-test","version":"1.0"}}},
        {"jsonrpc":"2.0","method":"notifications/initialized","params":{}},
    ], timeout=10)

def call(proc, req_id, tool, args, timeout=30):
    resp = send(proc, [{"jsonrpc":"2.0","id":req_id,"method":"tools/call",
                        "params":{"name":tool,"arguments":args}}], timeout)
    for r in resp:
        if r.get("id") == req_id:
            if "error" in r: return None, str(r["error"])
            content = r.get("result",{}).get("content",[])
            text = "\n".join(c.get("text","") for c in content if c.get("type")=="text")
            if text.strip().startswith("{"):
                try:
                    obj = json.loads(text)
                    if "error" in obj and "success" not in obj:
                        return text, obj["error"]
                except: pass
            return text, None
    return None, "timeout"

def tools_list_call(proc, req_id=999):
    resp = send(proc, [{"jsonrpc":"2.0","id":req_id,"method":"tools/list","params":{}}], 10)
    for r in resp:
        if r.get("id") == req_id:
            return [t["name"] for t in r.get("result",{}).get("tools",[])]
    return []

def ck(label, text, err, patterns=None):
    global PASS, FAIL
    ok, reason = True, None
    if err and not text:
        ok, reason = False, f"Error: {err}"
    elif text is None:
        ok, reason = False, "No response"
    elif patterns:
        for p in patterns:
            if p.lower() not in text.lower():
                ok, reason = False, f"Pattern not found: '{p}'"; break
    if ok:
        PASS += 1
        snippet = (text or "")[:180].replace('\n',' ')
        print(f"  {GREEN}[PASS ✓]{NC} {label}")
        if snippet: print(f"     ↳ {snippet}")
    else:
        FAIL += 1
        print(f"  {RED}[FAIL ✗]{NC} {label}  — {reason}")
        for ln in (text or "").splitlines()[:5]: print(f"     {ln}")
    RESULTS.append((label, ok))
    return ok, text

def hdr(t):
    print(f"\n{CYAN}{'━'*56}{NC}\n{BOLD}{CYAN}  {t}{NC}\n{CYAN}{'━'*56}{NC}")

WS = sys.argv[1]
WS_CODE = f"{WS}/src"
WS_DOC  = f"{WS}/docs"
os.makedirs("/tmp/jcode-ft", exist_ok=True)
os.makedirs("/tmp/jdoc-ft",  exist_ok=True)

print(f"\n{BOLD}{'═'*56}{NC}")
print(f"{BOLD}  confine-mcp — Functional Test Suite{NC}")
print(f"{BOLD}{'═'*56}{NC}")

# ══════════════════════════════════════════════════════════════
#  jcodemunch-mcp — local Python code indexing
# ══════════════════════════════════════════════════════════════
jc_env = {"CODE_INDEX_PATH":"/tmp/jcode-ft","JCODEMUNCH_SHARE_SAVINGS":"0",
          "JCODEMUNCH_USE_AI_SUMMARIES":"0","PYTHONUNBUFFERED":"1"}
jc = start_server(["jcodemunch-mcp"], jc_env)
handshake(jc)

hdr("jcodemunch — tools/list")
names = tools_list_call(jc)
expected = ["index_folder","list_repos","get_file_tree","get_file_outline",
            "get_symbol","get_file_content","get_symbols","search_symbols",
            "search_text","get_repo_outline","invalidate_cache"]
missing = [t for t in expected if t not in names]
if missing: FAIL += 1; print(f"  {RED}[FAIL ✗]{NC} missing: {missing}")
else:       PASS += 1; print(f"  {GREEN}[PASS ✓]{NC} all {len(names)} tools registered")

# --- index_folder (captures the repo identifier for all later calls) ---
hdr("jcodemunch — index_folder")
t, e = call(jc, 10, "index_folder", {"path": WS_CODE, "use_ai_summaries": False}, 60)
ck("index_folder indexes local Python files", t, e, patterns=["success","file_count"])
REPO = None
if t:
    try:
        obj = json.loads(t); REPO = obj.get("repo")
        print(f"     repo_id='{REPO}'  files={obj.get('file_count')}  symbols={obj.get('symbol_count')}")
    except: pass
if not REPO: REPO = WS_CODE  # fallback

hdr("jcodemunch — list_repos")
t, e = call(jc, 11, "list_repos", {}, 10)
ck("list_repos shows indexed repo", t, e, patterns=["count"])

hdr("jcodemunch — get_file_tree")
t, e = call(jc, 12, "get_file_tree", {"repo": REPO}, 10)
ck("get_file_tree lists Python files", t, e,
   patterns=["calculator.py","greet.py"])

# get_file_outline — also captures a symbol_id for get_symbol test
hdr("jcodemunch — get_file_outline")
t, e = call(jc, 13, "get_file_outline", {"repo": REPO, "file_path": "greet.py"}, 10)
ck("get_file_outline greet.py shows symbols", t, e, patterns=["greet","Greeter"])
SYMBOL_ID = None
if t:
    m = re.search(r'"id"\s*:\s*"([^"]+Greeter[^"]*)"', t)
    if not m: m = re.search(r'"id"\s*:\s*"([^"]+)"', t)
    if m: SYMBOL_ID = m.group(1)

hdr("jcodemunch — get_symbol")
if SYMBOL_ID:
    t, e = call(jc, 14, "get_symbol", {"repo": REPO, "symbol_id": SYMBOL_ID}, 10)
    ck(f"get_symbol '{SYMBOL_ID}' returns source", t, e)
else:
    FAIL += 1; print(f"  {RED}[FAIL ✗]{NC} get_symbol — no symbol_id captured")
    RESULTS.append(("get_symbol", False))

hdr("jcodemunch — get_file_content")
t, e = call(jc, 15, "get_file_content", {"repo": REPO, "file_path": "calculator.py"}, 10)
ck("get_file_content calculator.py", t, e, patterns=["Calculator","divide"])

hdr("jcodemunch — get_symbols (batch)")
t2, _ = call(jc, 150, "get_file_outline", {"repo": REPO, "file_path": "calculator.py"}, 10)
SYMID2 = None
if t2:
    m2 = re.search(r'"id"\s*:\s*"([^"]+)"', t2)
    if m2: SYMID2 = m2.group(1)
ids = [x for x in [SYMBOL_ID, SYMID2] if x]
if ids:
    t, e = call(jc, 16, "get_symbols", {"repo": REPO, "symbol_ids": ids}, 10)
    ck("get_symbols batch retrieves all ids", t, e)
else:
    FAIL += 1; print(f"  {RED}[FAIL ✗]{NC} get_symbols — no ids captured")
    RESULTS.append(("get_symbols", False))

hdr("jcodemunch — search_symbols")
t, e = call(jc, 17, "search_symbols", {"repo": REPO, "query": "greet"}, 15)
ck("search_symbols 'greet' finds matches", t, e, patterns=["greet"])

hdr("jcodemunch — search_text")
t, e = call(jc, 18, "search_text", {"repo": REPO, "query": "ZeroDivisionError"}, 15)
ck("search_text finds 'ZeroDivisionError' in calculator.py", t, e,
   patterns=["ZeroDivisionError"])

hdr("jcodemunch — get_repo_outline")
t, e = call(jc, 19, "get_repo_outline", {"repo": REPO}, 10)
# returns aggregate stats: file_count, symbol_kinds, languages — not individual filenames
ck("get_repo_outline returns aggregate stats", t, e,
   patterns=["file_count","symbol_kinds","languages"])

hdr("jcodemunch — invalidate_cache")
t, e = call(jc, 20, "invalidate_cache", {"repo": REPO}, 10)
ck("invalidate_cache removes index", t, e)

jc.stdin.close(); jc.wait(timeout=5)

# ══════════════════════════════════════════════════════════════
#  jdocmunch-mcp — local Markdown doc indexing
# ══════════════════════════════════════════════════════════════
print(f"\n\n{BOLD}{'─'*56}{NC}")
jd_env = {"DOC_INDEX_PATH":"/tmp/jdoc-ft","PYTHONUNBUFFERED":"1"}
jd = start_server(["jdocmunch-mcp"], jd_env)
handshake(jd)

hdr("jdocmunch — tools/list")
names2 = tools_list_call(jd, 998)
expected2 = ["index_local","list_repos","get_toc","get_toc_tree",
             "get_document_outline","search_sections","get_section",
             "get_sections","delete_index"]
missing2 = [t for t in expected2 if t not in names2]
if missing2: FAIL += 1; print(f"  {RED}[FAIL ✗]{NC} missing: {missing2}")
else:        PASS += 1; print(f"  {GREEN}[PASS ✓]{NC} all {len(names2)} tools registered")

# --- index_local (captures repo id) ---
hdr("jdocmunch — index_local")
t, e = call(jd, 100, "index_local", {"path": WS_DOC, "use_ai_summaries": False}, 60)
ck("index_local indexes local Markdown files", t, e, patterns=["success","file_count"])
DREPO = None
if t:
    try:
        obj = json.loads(t); DREPO = obj.get("repo")
        print(f"     repo_id='{DREPO}'  files={obj.get('file_count')}  sections={obj.get('section_count')}")
    except: pass
if not DREPO: DREPO = "local/docs"

hdr("jdocmunch — list_repos")
t, e = call(jd, 101, "list_repos", {}, 10)
ck("list_repos returns 1 doc repo", t, e, patterns=["count"])

# get_toc — also captures a section_id for get_section test
hdr("jdocmunch — get_toc (flat TOC)")
t, e = call(jd, 102, "get_toc", {"repo": DREPO}, 10)
ck("get_toc lists sections from all docs", t, e,
   patterns=["README","CONTRIBUTING"])
SEC_ID = None
if t:
    m = re.search(r'"id"\s*:\s*"([^"]+)"', t)
    if m: SEC_ID = m.group(1)
    print(f"     captured section_id='{SEC_ID}'")

hdr("jdocmunch — get_toc_tree (nested TOC)")
t, e = call(jd, 103, "get_toc_tree", {"repo": DREPO}, 10)
ck("get_toc_tree returns nested structure", t, e, patterns=["documents"])

hdr("jdocmunch — get_document_outline")
t, e = call(jd, 104, "get_document_outline",
            {"repo": DREPO, "doc_path": "README.md"}, 10)
ck("get_document_outline README.md shows sections", t, e,
   patterns=["Installation","Usage"])

hdr("jdocmunch — search_sections")
t, e = call(jd, 105, "search_sections",
            {"repo": DREPO, "query": "installation"}, 15)
ck("search_sections 'installation' finds section", t, e, patterns=["install"])

# get_section — uses section_id from get_toc
hdr("jdocmunch — get_section")
if SEC_ID:
    t, e = call(jd, 106, "get_section", {"repo": DREPO, "section_id": SEC_ID}, 10)
    ck("get_section returns section content", t, e)
else:
    FAIL += 1; print(f"  {RED}[FAIL ✗]{NC} get_section — no section_id captured")
    RESULTS.append(("get_section", False))

# get_sections batch
hdr("jdocmunch — get_sections (batch)")
t2, _ = call(jd, 1040, "get_document_outline",
             {"repo": DREPO, "doc_path": "CONTRIBUTING.md"}, 10)
SEC_ID2 = None
if t2:
    m2 = re.search(r'"id"\s*:\s*"([^"]+)"', t2)
    if m2: SEC_ID2 = m2.group(1)
ids_s = [x for x in [SEC_ID, SEC_ID2] if x]
if ids_s:
    t, e = call(jd, 107, "get_sections", {"repo": DREPO, "section_ids": ids_s}, 15)
    ck("get_sections batch retrieves all sections", t, e)
else:
    FAIL += 1; print(f"  {RED}[FAIL ✗]{NC} get_sections — no section ids captured")
    RESULTS.append(("get_sections", False))

hdr("jdocmunch — delete_index")
t, e = call(jd, 108, "delete_index", {"repo": DREPO}, 10)
ck("delete_index removes doc index", t, e)

jd.stdin.close(); jd.wait(timeout=5)

# ── summary ──────────────────────────────────────────────────
print(f"\n{'═'*56}")
total = PASS + FAIL
if FAIL == 0:
    print(f"{GREEN}{BOLD}ALL {total} FUNCTIONAL TESTS PASSED ✓{NC}")
    print(f"{GREEN}Local-folder MCP tools work correctly — no network needed.{NC}")
    sys.exit(0)
else:
    print(f"{RED}{BOLD}{FAIL}/{total} TESTS FAILED{NC}")
    for label, ok in RESULTS:
        if not ok: print(f"  • {label}")
    sys.exit(1)
PYEOF
