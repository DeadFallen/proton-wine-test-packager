#!/usr/bin/env bash
set -euo pipefail

mkdir -p wine-tools
cd wine-tools
../configure --without-x --without-vulkan --without-wayland --disable-tests
make -j"$(nproc)" __tooldeps__ nls/all
