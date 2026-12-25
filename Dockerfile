# SageMath + CUDA 12.9 + CuPy + Numba, for STRIX (GTX 980 Ti, Maxwell, compute capability 5.2).
# CUDA must stay at 12.x: CUDA 13 dropped Maxwell.
ARG SAGE_TAG=10.10
FROM sagemath/sagemath:${SAGE_TAG}

ARG CUDA=12-9
ARG CUPY=14.3.0
ARG NUMBA=0.68.1

USER root
RUN set -eux; \
    export DEBIAN_FRONTEND=noninteractive; \
    apt-get update; \
    apt-get install -y --no-install-recommends ca-certificates curl make git; \
    curl -fsSLo /tmp/k.deb https://developer.download.nvidia.com/compute/cuda/repos/ubuntu2404/x86_64/cuda-keyring_1.1-1_all.deb; \
    dpkg -i /tmp/k.deb; rm /tmp/k.deb; \
    apt-get update; \
    apt-get install -y --no-install-recommends \
        cuda-nvcc-${CUDA} cuda-cudart-dev-${CUDA} cuda-nvrtc-dev-${CUDA} \
        libcublas-dev-${CUDA} libcufft-dev-${CUDA} libcurand-dev-${CUDA} \
        libcusolver-dev-${CUDA} libcusparse-dev-${CUDA} libnvjitlink-dev-${CUDA}; \
    d=/usr/local/cuda-$(echo ${CUDA} | tr - .); \
    ln -sfn "$d" /usr/local/cuda; \
    # large static libraries nobody links here; keep libcudart_static.a (nvcc's default)
    find "$d/" -name '*_static*.a' ! -name 'libcudart_static.a' -delete; \
    echo /usr/local/cuda/lib64 > /etc/ld.so.conf.d/cuda.conf; ldconfig; \
    rm -rf /var/lib/apt/lists/*

ENV CUDA_PATH=/usr/local/cuda
ENV PATH=/usr/local/cuda/bin:${PATH}

# Into Sage's own Python, with every package Sage already has pinned at its present version,
# so pip fails rather than changing anything Sage depends on.
USER sage
RUN set -eux; \
    sage -python -m pip list --format=freeze | grep -E '^(numpy|scipy|cython|matplotlib|ipython|mpmath|sympy)==' -i > /tmp/pins.txt; \
    cat /tmp/pins.txt; \
    sage -python -m pip install --no-cache-dir -c /tmp/pins.txt \
        "cupy-cuda12x==${CUPY}" "numba==${NUMBA}" h5py pandas; \
    rm /tmp/pins.txt; \
    sage -python -c "import cupy, numba, numpy; print(cupy.__version__, numba.__version__, numpy.__version__)"

COPY --chown=sage:sage tests /home/sage/tests
