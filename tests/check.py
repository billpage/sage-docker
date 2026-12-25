"""CuPy and Numba check. Run with: sage -python check.py   (needs --gpus)"""
import time, numpy as np, cupy as cp, numba, scipy
print("cupy", cp.__version__, "numba", numba.__version__, "numpy", np.__version__, "scipy", scipy.__version__)
print(cp.cuda.runtime.getDeviceProperties(0)["name"].decode(),
      "cc", cp.cuda.Device(0).compute_capability, "CUDA", cp.cuda.runtime.runtimeGetVersion())
bad = 0
def report(name, err, tol):
    global bad
    ok = err < tol; bad += not ok
    print(f"{name:34s} max error {err:.1e}  {'ok' if ok else 'FAIL'}")
r = np.random.default_rng(0)
a = r.normal(size=(1000, 1000))
report("matmul float64 (cuBLAS)", float(abs(cp.asnumpy(cp.asarray(a) @ cp.asarray(a)) - a @ a).max()), 1e-10)
z = r.normal(size=(1024, 1024)) + 1j * r.normal(size=(1024, 1024))
report("fft2 complex128 (cuFFT)", float(abs(cp.asnumpy(cp.fft.fft2(cp.asarray(z))) - np.fft.fft2(z)).max()), 1e-9)
s = a[:200, :200] + 50 * np.eye(200)
b = np.ones(200)
report("solve float64 (cuSOLVER)", float(abs(cp.asnumpy(cp.linalg.solve(cp.asarray(s), cp.asarray(b))) - np.linalg.solve(s, b)).max()), 1e-12)
k = cp.ElementwiseKernel("float64 x", "float64 y", "y = sin(x)*exp(-0.1*x*x);", "gauss_sine")
report("compiled kernel (NVRTC)", float(abs(cp.asnumpy(k(cp.asarray(a))) - np.sin(a) * np.exp(-0.1 * a * a)).max()), 1e-14)
report("sum float64 (CUB)", abs(float(cp.asarray(a).sum()) - a.sum()), 1e-9)
report("sort (Thrust)", float(abs(cp.asnumpy(cp.sort(cp.asarray(a.ravel()))) - np.sort(a.ravel())).max()), 1e-300)
m = float(cp.random.RandomState(1).normal(size=4_000_000).mean())
report("cuRAND normal mean", abs(m), 5 / 2000)
@numba.njit(parallel=True)
def tot(x):
    t = 0.0
    for i in numba.prange(x.size): t += np.sin(x[i])
    return t
x = r.normal(size=1_000_000)
report("numba prange", abs(tot(x) - np.sin(x).sum()), 1e-8)
raise SystemExit(1 if bad else 0)
