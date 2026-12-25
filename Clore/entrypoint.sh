#!/bin/bash
set -euo pipefail
export LC_ALL=C

fail() { printf 'PearlHash configuration: %s\n' "$1" >&2; exit 64; }
miner=/opt/wildrig/wildrig-multi
probe=/opt/wildrig/cuda-probe
mode=${1-mine}
usage='Use mine, --check-config, --gpu-check, --help, or --version.'
(( $# <= 1 )) || fail "$usage"
case "$mode" in
    --help|--version) exec "$miner" "$mode" ;;
    --gpu-check) exec "$probe" ;;
    mine|--check-config) ;;
    *) fail "$usage" ;;
esac

wallet=${PRL_WALLET-}
worker=${PRL_WORKER-clore}
pool=${PRL_POOL-pool.pearlhash.xyz:9000}
[[ -n $wallet ]] || fail 'PRL_WALLET is required; use your public Pearl mainnet receive address.'
[[ $wallet =~ ^prl1[qpzry9x8gf2tvdw0s3jn54khce6mua7l]{20,83}$ ]] || fail 'PRL_WALLET must look like a lowercase prl1 mainnet address.'
[[ $worker =~ ^[a-zA-Z0-9._-]{1,32}$ ]] || fail 'PRL_WORKER must be 1–32 letters, digits, dots, underscores, or hyphens.'

label='[a-zA-Z0-9]([a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?'
[[ $pool =~ ^(stratum\+(tcp|ssl)://)?($label(\.$label)*):([0-9]{1,5})$ ]] || fail 'PRL_POOL must be host:port or stratum+tcp/ssl://host:port.'
port=${pool##*:}
(( 10#$port >= 1 && 10#$port <= 65535 )) || fail 'PRL_POOL port must be between 1 and 65535.'

argv=(--algo pearlhash --url "$pool" --user "$wallet" --worker "$worker" --no-color)
extra=${PRL_EXTRA_ARGS-}
[[ $extra != *$'\n'* && $extra != *$'\r'* ]] || fail 'PRL_EXTRA_ARGS must be a single line.'
read -r -a tokens <<< "$extra"
while (( ${#tokens[@]} )); do
    (( ${#tokens[@]} >= 2 )) || fail 'PRL_EXTRA_ARGS needs a value after each flag.'
    option=${tokens[0]} value=${tokens[1]}
    case "$option" in
        --gpu-list) pattern='^[0-9]+(,[0-9]+)*$' ;;
        --gpu-intensity) pattern='^([1-9]|[1-5][0-9]|6[0-4])$' ;;
        --pearlhash-kernel) pattern='^[12]$' ;;
        --print-time) pattern='^[1-9][0-9]{0,4}$' ;;
        *) fail 'PRL_EXTRA_ARGS accepts --gpu-list, --gpu-intensity, --pearlhash-kernel, and --print-time.' ;;
    esac
    [[ $value =~ $pattern ]] || fail "Invalid value for $option in PRL_EXTRA_ARGS."
    argv+=("$option" "$value")
    tokens=("${tokens[@]:2}")
done

if [[ $mode == --check-config ]]; then
    printf '%q ' "$miner" "${argv[@]}"
    printf '\n'
    exit 0
fi

if ! "$probe"; then
    printf 'PearlHash startup: no working NVIDIA CUDA device; check the host driver and Docker GPU access.\n' >&2
    exit 69
fi

exec "$miner" "${argv[@]}"
