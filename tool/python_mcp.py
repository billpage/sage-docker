#!/usr/bin/env python3
"""python_mcp.py: lets claude.ai chats run Python, C and CUDA on Bill's STRIX server.

Tools: run_python (waits), submit_job, job_status, job_fetch, job_cancel. All of them call
PY_RUNNER: run_python_container.sh on STRIX, run_python_ssh.sh elsewhere. The programs run in
the "sage" container (Sage's Python, with CuPy and Numba, gcc, nvcc) under
~/sage-work/python/<id> on STRIX. A copy of what was sent, and of every fetched file, is kept
under ~/sage-work/host-runs/<id>/ on the calling machine.

Started by the Claude desktop app as a local stdio MCP server, with the same venv as
sage_mcp.py (MCP Python SDK 2.x).
"""
import io
import os
import pathlib
import re
import subprocess
import tarfile
import time

from mcp.server.mcpserver import MCPServer

RUNNER = os.path.expanduser(
    os.environ.get("PY_RUNNER", "~/maple-connector/run_python_container.sh"))
RUNS = pathlib.Path(os.path.expanduser(os.environ.get("PY_RUNS", "~/sage-work/host-runs")))
MAX_TIMEOUT = 1800        # seconds, run_python and the wait in job_status
MAX_HOURS = 24 * 14
MAX_OUTPUT = 100_000      # characters returned to the chat

STATUS = {0: "ok", 1: "the program failed", 2: "usage error",
          3: "container not reachable (is the 'sage' container running? ssh to STRIX?)"}

server = MCPServer(
    "python",
    instructions=(
        "Runs plain Python 3.12 (NumPy, SciPy, CuPy, Numba, Matplotlib, pandas, h5py) in "
        "the 'sage' container on STRIX: 6 cores / 12 threads, GTX 980 Ti (6 GB, CUDA 12.9), "
        "gcc and nvcc. Each run has its own directory; `files` adds C, CUDA or data files "
        "beside main.py, which compiles and runs them with subprocess. print() what you want "
        "to see. Use run_python up to 30 minutes, submit_job for longer. C: gcc -Ofast "
        "-march=native -fopenmp x.c -lm with '#pragma omp simd' inner loops. CUDA: nvcc -O3 "
        "-arch=sm_52 -Wno-deprecated-gpu-targets. Long jobs should print progress and save "
        "checkpoints: a restart of the container ends them."),
)


def _call(args, timeout, stdin=None):
    """Run the runner; never let it read our own stdin, which is the MCP stream."""
    kw = {"input": stdin} if stdin is not None else {"stdin": subprocess.DEVNULL}
    try:
        p = subprocess.run([RUNNER, *args], capture_output=True, timeout=timeout, **kw)
        return p.returncode, p.stdout.decode(errors="replace"), p.stderr.decode(errors="replace")
    except subprocess.TimeoutExpired:
        return 124, "", ""


def _clip(text, where):
    if len(text) <= MAX_OUTPUT:
        return text
    half = MAX_OUTPUT // 2
    return (f"{text[:half]}\n[... {len(text) - 2 * half} characters left out; "
            f"{where} ...]\n{text[-half:]}")


def _bundle(code, files):
    """Tar stream with main.py and the extra files; also the list of (path, text)."""
    items = [("main.py", code)]
    for path, text in (files or {}).items():
        p = pathlib.PurePosixPath(path)
        if p.is_absolute() or ".." in p.parts or not p.name or p.parts[0].startswith("."):
            raise ValueError(f"bad file name: {path!r}")
        if str(p) in ("main.py", "job.log"):
            raise ValueError(f"{path} is reserved")
        items.append((str(p), text))
    buf = io.BytesIO()
    with tarfile.open(fileobj=buf, mode="w") as tar:
        for path, text in items:
            data = text.encode()
            info = tarfile.TarInfo(path)
            info.size, info.mode, info.mtime = len(data), 0o644, int(time.time())
            tar.addfile(info, io.BytesIO(data))
    return buf.getvalue(), items


def _keep(run_id, items):
    for path, text in items:
        dst = RUNS / run_id / path
        dst.parent.mkdir(parents=True, exist_ok=True)
        dst.write_text(text)
    return RUNS / run_id


def _label(name):
    return "".join(c if c.isascii() and (c.isalnum() or c in "-_") else "_" for c in name)[:50] or "run"


@server.tool()
def run_python(code: str, name: str = "run", timeout: int = 300,
               files: dict[str, str] | None = None) -> str:
    """Run a Python program on Bill's server and return its output.

    code: complete Python source (plain Python, not Sage). print() what you want back.
    name: short label used in the run's id.
    timeout: seconds before the run is killed (max 1800; use submit_job for more).
    files: optional extra text files placed beside the program, e.g.
           {"rk4.c": "...", "kernel.cu": "..."}; compile them with subprocess.

    Returns a status line, the run's id (its files can be fetched with job_fetch), and
    everything printed.
    """
    try:
        data, items = _bundle(code, files)
    except ValueError as e:
        return f"status: {e}"
    timeout = max(1, min(int(timeout), MAX_TIMEOUT))
    rc, out, err = _call(["run", "-", str(timeout), _label(name)], timeout + 60, data)
    run_id = ""
    m = re.match(r"id: (\S+)\n", out)
    if m:
        run_id, out = m.group(1), out[m.end():]
        (_keep(run_id, items) / "output.txt").write_text(out)
    status = f"timed out after {timeout}s" if rc == 124 else STATUS.get(rc, f"exit code {rc}")
    if err.strip():
        out += f"\n[stderr]\n{err}"
    where = f"full output in {RUNS / run_id / 'output.txt'}" if run_id else "not saved"
    return f"status: {status}\nid: {run_id or '-'}\n---\n{_clip(out, where)}"


@server.tool()
def submit_job(code: str, name: str, hours: float = 24,
               files: dict[str, str] | None = None, queue: bool = True) -> str:
    """Start a long Python program in the background on Bill's server; returns its job id.

    code, files: as for run_python. The program runs in its own directory; write results
          there (np.save, CSV, ...) and print progress, which goes to job.log.
    name: short label used in the job's id.
    hours: time limit (default 24, max 336).
    queue: True (default) runs queued jobs one at a time, so each has the whole machine;
           False starts at once, beside whatever is running.

    The job continues after the chat ends. Use job_status, job_fetch and job_cancel.
    """
    try:
        data, items = _bundle(code, files)
    except ValueError as e:
        return f"status: {e}"
    limit = int(max(1, min(float(hours), MAX_HOURS) * 3600))
    rc, out, err = _call(["submit", "-", str(limit), _label(name), "queue" if queue else "now"],
                         120, data)
    if rc != 0 or not out.strip():
        return f"status: not submitted: {STATUS.get(rc, f'exit code {rc}')}\n{out}{err}"
    job_id = out.split()[-1]
    _keep(job_id, items)
    return f"status: submitted\njob: {job_id}\ntime limit: {limit / 3600:g} h"


@server.tool()
def job_status(job_id: str = "", wait: int = 0) -> str:
    """State of one background job, or a list of recent jobs if job_id is empty.

    wait: seconds to wait for the job to end before answering (max 1800).

    For one job: state (queued / running / finished / failed / timed out / cancelled /
    lost), elapsed time, its files with sizes, and the last lines of job.log.
    """
    wait = max(0, min(int(wait), MAX_TIMEOUT))
    rc, out, err = _call(["status", job_id, str(wait)] if job_id else ["status"], wait + 60)
    if rc in (0, 1) and out.strip():
        return out
    return f"status: {STATUS.get(rc, f'exit code {rc}')}\n{out}{err}"


@server.tool()
def job_fetch(job_id: str, path: str = "job.log") -> str:
    """Fetch one file of a job or run_python run (default: the whole job.log).

    A copy is saved on the calling machine, and its path returned. Text is also returned
    here; for a long file the middle is left out. For binary data (.npy, .png, ...) only
    the saved path is returned: analyse it on the server with run_python instead, reading
    /home/sage/work/python/<job_id>/<path>.
    """
    if not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9_-]*", job_id or ""):
        return "status: bad job id"
    p = pathlib.PurePosixPath(path)
    if p.is_absolute() or ".." in p.parts or not p.name:
        return "status: bad path"
    dst = RUNS / job_id / p
    dst.parent.mkdir(parents=True, exist_ok=True)
    tmp = dst.with_name(dst.name + ".part")
    try:
        with open(tmp, "wb") as f:
            r = subprocess.run([RUNNER, "fetch", job_id, str(p)], stdin=subprocess.DEVNULL,
                               stdout=f, stderr=subprocess.PIPE, timeout=1800)
    except subprocess.TimeoutExpired:
        tmp.unlink()
        return "status: timed out while copying"
    if r.returncode != 0:
        tmp.unlink()
        return f"status: not fetched\n{r.stderr.decode(errors='replace')}"
    tmp.replace(dst)
    size = dst.stat().st_size
    head = f"status: ok\nsaved: {dst} ({size} bytes)"
    with open(dst, "rb") as f:
        if b"\0" in f.read(4096):
            return head + "\n(binary)"
    if size > 50_000_000:
        return head + "\n(too long to show)"
    return f"{head}\n---\n{_clip(dst.read_text(errors='replace'), 'full text in the saved file')}"


@server.tool()
def job_cancel(job_id: str) -> str:
    """Stop a queued or running job. Files it has already written are kept."""
    rc, out, err = _call(["cancel", job_id], 60)
    return (out + err).strip() or f"status: {STATUS.get(rc, f'exit code {rc}')}"


if __name__ == "__main__":
    server.run("stdio")
