#!/usr/bin/env bash
# Run from the repository root. Configuration mode only prints the argument vector.
set -euo pipefail
export LC_ALL=C
sh -n Core/Docker/supervisor.sh
bash -n Clore/entrypoint.sh
bash -n Tests/Test-Clore.sh

unset PRL_WALLET PRL_WORKER PRL_POOL PRL_EXTRA_ARGS
wallet=prl1$(printf 'q%.0s' {1..32})
check_config() {
    env "$@" bash Clore/entrypoint.sh --check-config
}

expect_invalid() {
    local output rc
    if output=$(check_config "$@" 2>&1); then
        echo "Unexpectedly accepted invalid configuration: $*" >&2
        exit 1
    else
        rc=$?
    fi
    if [[ $rc != 64 || $output != 'PearlHash configuration: '* ]]; then
        echo "Expected configuration error 64, got $rc: $output" >&2
        exit 1
    fi
}

expect_invalid
expect_invalid PRL_WALLET=invalid
export PRL_WALLET=$wallet
printf -v expected '%q ' /opt/wildrig/wildrig-multi --algo pearlhash --url pool.pearlhash.xyz:9000 \
    --user "$wallet" --worker clore --no-color
[[ $(check_config) == "$expected" ]] || { echo 'Unexpected default arguments' >&2; exit 1; }

pool=stratum+ssl://example.invalid:65535
extra=(--gpu-list 0,1 --gpu-intensity 64 --pearlhash-kernel 2 --print-time 30)
printf -v expected '%q ' /opt/wildrig/wildrig-multi --algo pearlhash --url "$pool" \
    --user "$wallet" --worker test-rig --no-color "${extra[@]}"
actual=$(check_config PRL_POOL="$pool" PRL_WORKER=test-rig PRL_EXTRA_ARGS="${extra[*]}")
[[ $actual == "$expected" ]] || { echo 'Unexpected configured arguments' >&2; exit 1; }

expect_invalid 'PRL_WORKER=two words'
expect_invalid PRL_POOL=example.invalid:0
expect_invalid PRL_POOL=example.invalid:65536
expect_invalid PRL_POOL=https://example.invalid:443
expect_invalid 'PRL_EXTRA_ARGS=--gpu-intensity 65'
expect_invalid 'PRL_EXTRA_ARGS=--gpu-list 0,,2'
expect_invalid 'PRL_EXTRA_ARGS=--print-time'
expect_invalid 'PRL_EXTRA_ARGS=--pearlhash-kernel 3'
expect_invalid 'PRL_EXTRA_ARGS=--worker other'
expect_invalid $'PRL_EXTRA_ARGS=--print-time 10\n--gpu-list 0'
echo 'Shell syntax and Clore configuration checks passed.'
