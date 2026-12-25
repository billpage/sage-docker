#!/usr/bin/env bash
# install.sh strix|asus : install the run_python and job tools for the Claude desktop app.
#   strix: runner = run_python_container.sh (local docker, container "sage")
#   asus (any other LAN machine): runner = run_python_ssh.sh (ssh to STRIX; install there first)
# Copies the files into ~/maple-connector (reusing its venv), adds mcpServers.python to
# ~/.config/Claude/claude_desktop_config.json (backup: .bak-python), and runs one test.
# The run_sage tool is not touched.
set -eu
role=${1:-}
here=$(cd "$(dirname "$0")" && pwd)
mc=$HOME/maple-connector
case $role in
    strix) runner=$mc/run_python_container.sh ;;
    asus)  runner=$mc/run_python_ssh.sh ;;
    *)     echo "usage: $0 strix|asus" >&2; exit 2 ;;
esac
[[ -x $mc/venv/bin/python ]] || { echo "missing $mc/venv (set up for maple/sage first)" >&2; exit 1; }

install -m 755 "$here/run_python_container.sh" "$here/run_python_ssh.sh" "$mc/"
install -m 644 "$here/python_mcp.py" "$mc/"
mkdir -p "$HOME/sage-work/host-runs"
(cd "$mc" && sha256sum python_mcp.py run_python_container.sh run_python_ssh.sh | cut -c1-16,65-)

cfg=$HOME/.config/Claude/claude_desktop_config.json
mkdir -p "$(dirname "$cfg")"
[[ -f $cfg ]] && cp "$cfg" "$cfg.bak-python"
python3 - "$cfg" "$mc" "$runner" <<'PY'
import json, os, sys
path, mc, runner = sys.argv[1:]
cfg = json.load(open(path)) if os.path.exists(path) else {}
cfg.setdefault("mcpServers", {})["python"] = {
    "command": f"{mc}/venv/bin/python",
    "args": [f"{mc}/python_mcp.py"],
    "env": {"PY_RUNNER": runner},
}
json.dump(cfg, open(path, "w"), indent=2)
print("desktop config mcpServers:", ", ".join(cfg["mcpServers"]))
PY

t=$(mktemp -d); trap 'rm -rf "$t"' EXIT
cat > "$t/install-test-$role.py" <<'PY'
import platform, numpy, cupy
print("Python", platform.python_version(), "NumPy", numpy.__version__, "CuPy", cupy.__version__)
print("7/2 =", 7/2, "(3.5 = plain Python, not Sage)")
try:
    print("GPU:", cupy.cuda.runtime.getDeviceProperties(0)["name"].decode(), "sum", int(cupy.arange(10).sum()))
except Exception as e:
    print("NO GPU:", e)
PY
echo "--- test run via $(basename "$runner")"
"$runner" run "$t/install-test-$role.py" 120 && echo "--- runner ok" || echo "--- runner exit $?"
echo "Now restart the Claude desktop app on this machine: killall -9 claude-desktop, then reopen it."
