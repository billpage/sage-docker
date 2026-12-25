# Sage + CUDA container on STRIX. See README.md.
SHELL := /bin/bash
.SHELLFLAGS := -o pipefail -c

SAGE_TAG ?= 10.10
IMAGE    ?= sage-cuda:$(SAGE_TAG)-cu12.9
NAME     ?= sage
WORK     ?= $(HOME)/sage-work
HOSTIP   ?= 192.168.4.73
PORT     ?= 8888
GPUS     ?= --gpus all
# Cap on the container's memory, so that a runaway job cannot starve the host (23 GiB).
MEMORY   ?= 16g
# GTX 980 Ti = sm_52. nvcc 12.9 warns that architectures before sm_75 are deprecated; harmless.
NVCC     ?= nvcc -O3 -arch=sm_52 -Wno-deprecated-gpu-targets

.PHONY: build trial check-cpu check switch rollback token shell status

build:
	docker build --build-arg SAGE_TAG=$(SAGE_TAG) --progress=plain -t $(IMAGE) . 2>&1 | tee build.log

# --entrypoint bash: the image's own entrypoint re-splits "bash -c '...'".
# Tests in throw-away containers; the running "sage" container is not touched.
trial:
	docker run --rm $(GPUS) --entrypoint bash $(IMAGE) -c 'nvidia-smi -L && cd ~/tests && \
	  sage -python check.py && $(NVCC) -o /tmp/check check.cu && /tmp/check'

check-cpu:
	docker run --rm --entrypoint bash $(IMAGE) -c 'sage -c "print(factor(2^64-1), integrate(exp(-x^2), x, -oo, oo))" && \
	  cd ~/tests && $(NVCC) -o /tmp/check check.cu && echo "nvcc: compiles for sm_52"'

# Replace the running container; the old one is kept, stopped, as $(NAME)-old.
switch:
	@! docker inspect $(NAME)-old >/dev/null 2>&1 || { echo "$(NAME)-old already exists: docker rm it first"; exit 1; }
	docker stop $(NAME) && docker rename $(NAME) $(NAME)-old
	docker run -d --name $(NAME) --restart unless-stopped --init $(GPUS) \
	  --memory $(MEMORY) --memory-swap $(MEMORY) --shm-size 4g \
	  -p $(HOSTIP):$(PORT):8888 -v $(WORK):/home/sage/work \
	  $(IMAGE) sage-jupyter

# Same tests inside the running container
check:
	docker exec $(NAME) bash -c 'nvidia-smi -L && cd ~/tests && \
	  sage -python check.py && $(NVCC) -o /tmp/check check.cu && /tmp/check'

rollback:
	docker inspect $(NAME)-old >/dev/null
	docker rm -f $(NAME) && docker rename $(NAME)-old $(NAME) && docker start $(NAME)

token:
	docker logs $(NAME) 2>&1 | grep token | tail -1

shell:
	docker exec -it $(NAME) bash

status:
	docker ps -a --filter name=$(NAME)
	docker images sage-cuda
