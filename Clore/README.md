# WildRig Multi for PearlHash on Clore.ai

This standalone `linux/amd64` image runs WildRig Multi as an unprivileged user. It does not require the PearlPilot tray app. It uses the official NVIDIA CUDA 12.8.1 Ubuntu 24.04 base pinned to its [amd64 manifest digest](https://hub.docker.com/layers/nvidia/cuda/12.8.1-base-ubuntu24.04/images/sha256-e711c99333fdfe8ae1e677b4972be6c5021f0128a1d31f775c7e58d88921b6a9).

[WildRig Multi 0.52.3](https://github.com/andru-kun/wildrig-multi/releases/tag/0.52.3) was the latest stable release when checked on November 14, 2026. Its notes report better PearlHash power efficiency on RTX 20, 30, 40 and 50 series cards. The build verifies the Linux archive against the [SHA-256 published by GitHub](https://github.com/andru-kun/wildrig-multi/releases/expanded_assets/0.52.3): `7308c95f7c8c4c0d82aade61bb4ab3366decae2b9d04ac47b8c1dc6d1bdd2c44`. Only the executable goes into the final image. The archive's `start-Pearl.sh` uses `--algo pearlhash --url … --user … --worker …` for PearlHash, including `--worker` even though the generic help text labels it as ProgPoW only.

## Build locally

Use Docker with BuildKit in Linux container mode. Run this from the repository root in PowerShell:

```powershell
docker buildx build --platform linux/amd64 --load -f .\Clore\Dockerfile -t wildrig-pearl:0.52.3 .
```

The Dockerfile's ignore file limits the build context to the image files and the shared CUDA probe source. The build needs access to Docker Hub, GitHub and the package mirrors. A GPU is only needed to run the GPU check or mine.

## Configure at runtime

| Variable | Value |
| --- | --- |
| `PRL_WALLET` | Required. Your public lowercase `prl1…` mainnet receive address. The entrypoint checks the shape; verify the address in your wallet before using it. |
| `PRL_POOL` | Defaults to `pool.pearlhash.xyz:9000`. Accepts `host:port`, `stratum+tcp://host:port`, and `stratum+ssl://host:port`. Use a compatible PearlHash endpoint and the port for the chosen protocol. WildRig 0.52.3 advertises the algorithm for `pearlhash.xyz`; changing the address does not make other pools supported. |
| `PRL_WORKER` | Defaults to `clore`. Use a different name for each rental: 1–32 ASCII letters, digits, dots, underscores or hyphens. |
| `PRL_EXTRA_ARGS` | Optional. Space-separated flag/value pairs, for example `--gpu-list 0,1 --print-time 30`. Allowed flags are `--gpu-list` (comma-separated indices), `--gpu-intensity` (1–64), `--pearlhash-kernel` (1 or 2), and `--print-time` (1–99999 seconds). Leave this unset to use WildRig's defaults on a new GPU. |

Use only your public payout address. The container needs no wallet key, recovery phrase, pool password or Clore API key. The miner logs to the container's stdout/stderr. Docker's `SIGTERM` goes through Tini to the miner. No ports or services are exposed by the image.

## Validate without mining

```powershell
docker run --rm --network none wildrig-pearl:0.52.3 --version
docker run --rm --network none wildrig-pearl:0.52.3 --help

# Synthetic value for argument inspection only; it is not a payout address.
$testWallet = 'prl1p' + ('q' * 58)
docker run --rm --network none -e "PRL_WALLET=$testWallet" -e PRL_WORKER=test-rig -e 'PRL_EXTRA_ARGS=--gpu-list 0,1 --print-time 30' wildrig-pearl:0.52.3 --check-config

# Both commands below should fail with a configuration message and exit code 64.
docker run --rm --network none wildrig-pearl:0.52.3 --check-config
docker run --rm --network none -e "PRL_WALLET=$testWallet" -e PRL_POOL=test.example:65536 wildrig-pearl:0.52.3 --check-config
```

WildRig 0.52.3 prints its version/help and exits with code 1. `--check-config` prints the exact argument vector in shell-escaped form and exits 0 for a valid configuration. It does not launch WildRig, use the GPU or check the pool. Its output includes the public address you provided.

## NVIDIA GPU check

On a Linux host, use an x86-64 system with a [compatible NVIDIA driver](https://docs.nvidia.com/cuda/archive/12.8.1/cuda-toolkit-release-notes/index.html) and the [NVIDIA Container Toolkit configured for Docker](https://docs.nvidia.com/datacenter/cloud-native/container-toolkit/latest/install-guide.html). Use Linux driver `570.124.06` or newer as a CUDA 12.8.1 baseline, and a newer version if required by the GPU model. On Windows, use [Docker Desktop's WSL2 backend](https://docs.docker.com/desktop/features/gpu/) and a current NVIDIA Windows driver that supports WSL2.

```powershell
docker run --rm --network none --gpus all --cap-drop ALL --security-opt no-new-privileges wildrig-pearl:0.52.3 --gpu-check
```

This checks CUDA driver initialization and prints the visible devices and their compute capabilities. It runs no mining kernels and makes no pool connection. Mining startup runs the same check and exits with code 69 if CUDA or all GPUs are unavailable. By default, WildRig chooses from all GPUs exposed to the container. Use `--gpu-list` only to restrict that selection. The image is for NVIDIA GPUs that [WildRig supports for PearlHash](https://wildrig.cc/); seeing a GPU in the probe does not certify mining support or performance on that model.

The CUDA check passed on a local RTX 5090 with Docker Desktop/WSL2. WildRig's separate `--print-devices` OpenCL diagnostic crashed in that environment, including in the existing PearlPilot image. Use `--gpu-check` to test CUDA visibility. No pool login, share submission, mining kernels, or Clore deployment were tested.

## Upload to Docker Hub

Create a public repository named `wildrig-pearl` under your Docker Hub account. From your own terminal, run:

```powershell
$hubUser = 'YOUR_DOCKER_HUB_USERNAME'
$remote = "${hubUser}/wildrig-pearl:0.52.3"
docker login --username $hubUser
docker tag wildrig-pearl:0.52.3 $remote
docker push $remote
```

## Configure Clore.ai

1. In [Marketplace → Rent](https://docs.clore.ai/for-renters/docker-images), select an NVIDIA machine that supports the driver and GPU described above. Use a host that permits mining and allows outbound connections to your selected pool port.
2. Choose a custom Docker image and enter `YOUR_DOCKER_HUB_USERNAME/wildrig-pearl:0.52.3`.
3. Add `PRL_WALLET` with your public receive address and `PRL_WORKER` with a unique worker name. Leave `PRL_POOL` unset for PearlHash's default endpoint. Leave `PRL_EXTRA_ARGS` unset unless you want to tune a specific GPU or select a subset.
4. Leave **Ports** and **Startup command** blank. Keep the image's own entrypoint; leave Clore's [automatic SSH entrypoint](https://docs.clore.ai/for-hosts/api) disabled. The pool connection is outbound and needs no port forwarding.
5. Submitting the order rents the host and starts mining when the container boots. Check the pool dashboard for the expected worker and accepted shares. When finished, use [My Orders → Stop and confirm](https://docs.clore.ai/guides/getting-started/faq#how-do-i-stop-an-order) and verify the order ended. **Stopping WildRig or its container may leave the rental running and billing.**
