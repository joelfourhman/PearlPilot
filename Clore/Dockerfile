# syntax=docker/dockerfile:1
FROM nvidia/cuda:12.8.1-base-ubuntu24.04@sha256:e711c99333fdfe8ae1e677b4972be6c5021f0128a1d31f775c7e58d88921b6a9 AS cuda

FROM cuda AS unpack
ADD --checksum=sha256:7308c95f7c8c4c0d82aade61bb4ab3366decae2b9d04ac47b8c1dc6d1bdd2c44 https://github.com/andru-kun/wildrig-multi/releases/download/0.52.3/wildrig-multi-linux-0.52.3.tar.gz /wildrig.tar.gz
# Copy out only the binary; upstream examples contain sample payout addresses.
RUN mkdir /out && tar -xOzf /wildrig.tar.gz wildrig-multi > /out/wildrig-multi \
    && test -s /out/wildrig-multi && chmod 0555 /out/wildrig-multi

FROM cuda AS probe-build
RUN apt-get update \
    && apt-get install -y --no-install-recommends gcc libc6-dev \
    && rm -rf /var/lib/apt/lists/*
COPY Core/Docker/cuda-probe.c /tmp/cuda-probe.c
RUN gcc -O2 -Wall -Wextra -Werror -o /tmp/cuda-probe /tmp/cuda-probe.c -ldl

FROM cuda
LABEL org.opencontainers.image.title="WildRig Multi for PearlHash" \
      org.opencontainers.image.version="0.52.3" \
      org.opencontainers.image.url="https://github.com/andru-kun/wildrig-multi/releases/tag/0.52.3"

RUN apt-get update \
    && apt-get install -y --no-install-recommends ca-certificates ocl-icd-libopencl1 tini \
    && rm -rf /var/lib/apt/lists/* \
    && mkdir -p /etc/OpenCL/vendors \
    && printf 'libnvidia-opencl.so.1\n' > /etc/OpenCL/vendors/nvidia.icd

COPY --from=unpack /out/wildrig-multi /opt/wildrig/wildrig-multi
COPY --from=probe-build --chmod=0555 /tmp/cuda-probe /opt/wildrig/cuda-probe
COPY --chmod=0555 Clore/entrypoint.sh /usr/local/bin/pearl-entrypoint

ENV NVIDIA_VISIBLE_DEVICES=all NVIDIA_DRIVER_CAPABILITIES=compute,utility HOME=/tmp
WORKDIR /tmp
USER 65532:65532
STOPSIGNAL SIGTERM
ENTRYPOINT ["/usr/bin/tini", "--", "/usr/local/bin/pearl-entrypoint"]
CMD ["mine"]
