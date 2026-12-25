# sage-docker: SageMath with CUDA, on STRIX

The official `sagemath/sagemath:10.10` image plus CUDA 12.9 (`nvcc`, cuBLAS, cuFFT, cuRAND,
cuSOLVER, cuSPARSE), CuPy 14.3.0, Numba 0.68.1, h5py and pandas. One container for Sage,
Python, C and CUDA C. It takes the place of the container named `sage`, so `run_sage` and
Jupyter keep working without any change to their settings.

This repository is the source of truth. Measurements, decisions and the acceptance test
(2026-12-24) are in the Compute project, `claude/strix-python-container-plan.md`; how to use
the tools is in the `server-compute` skill of `billpage/claude-plugins`.

## Install (on STRIX)

    cd ~/sage-docker
    make build       # downloads about 2 GB, adds about 6 GB of disk
    make trial       # GPU tests in throw-away containers; the running container is untouched
    make switch      # replace the running container; the old one is kept as sage-old
    make check       # same tests in the new container

`make rollback` puts the old container back. Once satisfied: `docker rm sage-old`.
`make switch` changes the Jupyter token: `make token`. Anything installed by hand inside the
old container (outside `~/sage-work`) is not carried over.

## The Claude tools (`tool/`)

    ./tool/install.sh strix     # on STRIX, after make switch
    ./tool/install.sh asus      # on ASUS, after STRIX; reaches STRIX over ssh

Then restart the Claude desktop app on that machine (`killall -9 claude-desktop`, reopen).
This adds a local MCP server `python` beside `sage`; `run_sage` is not changed.

| Tool | |
|---|---|
| `run_python(code, name, timeout, files)` | run and wait, up to 30 minutes |
| `submit_job(code, name, hours, files, queue)` | background job; queued jobs run one at a time |
| `job_status(job_id, wait)` | state, files and end of the log; without an id, a list |
| `job_fetch(job_id, path)` | copy one file back (default `job.log`) |
| `job_cancel(job_id)` | stop a queued or running job |

`files` puts C, CUDA or data files beside the program. The same commands work in a terminal:
`~/maple-connector/run_python_container.sh run|submit|status|fetch|cancel` (on ASUS,
`run_python_ssh.sh`). Every run keeps its directory, `~/sage-work/python/<id>/` on STRIX;
delete old ones by hand. Jobs run at low priority (`nice`), and a restart of the container
or of STRIX ends them (state `lost`), so long programs should save checkpoints.

## Use

| Language | How |
|---|---|
| Sage | `sage file.sage` |
| Python, CuPy, Numba | `sage file.py` (not rewritten by Sage's preparser) |
| C | `gcc -Ofast -march=native -fopenmp x.c -lm`, with `#pragma omp simd` on inner loops |
| CUDA C | `nvcc -O3 -arch=sm_52 -Wno-deprecated-gpu-targets` |

Put CuPy and NumPy code in a `.py` file. In a `.sage` file `0.1` and `2` become Sage objects,
which CuPy may refuse and which are slow in loops.

## Limits

- **Stay on CUDA 12.x.** CUDA 13 removed Maxwell (GTX 980 Ti, compute capability 5.2), and
  driver 580 is the last branch for it.
- Double precision on this GPU runs at 1/32 of single precision.
- The 6 GB of GPU memory is shared with the `maple` container and the desktop.
- `make switch` caps the container at 16 GB of memory (`MEMORY=`), of STRIX's 23.
- `docker run IMAGE bash -c '...'` does not work as expected, because the image's entrypoint
  re-splits its arguments. Use `--entrypoint bash`, or `docker exec`.
