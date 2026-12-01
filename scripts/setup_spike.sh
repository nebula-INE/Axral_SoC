#!/usr/bin/env bash
# Spike（RISC-V ISA シミュレータ）と RISC-V クロスコンパイラを導入する（Ubuntu / Linux Mint）。
# 使い方: ./scripts/setup_spike.sh   （初回は Spike のビルドで十数分かかる）
# 完了後、~/.bashrc に PATH を追加すること:  export PATH="$HOME/spike/bin:$PATH"
set -euo pipefail

SPIKE_COMMIT=7df94dc089650d157b48cfb2f6bf935166fc6124
PREFIX="${SPIKE_PREFIX:-$HOME/spike}"

sudo apt-get update
sudo apt-get install -y gcc-riscv64-unknown-elf binutils-riscv64-unknown-elf \
  device-tree-compiler libboost-regex-dev libboost-system-dev libboost-thread-dev \
  build-essential git autoconf automake

if [ -x "$PREFIX/bin/spike" ]; then
  echo "Spike は導入済み: $PREFIX/bin/spike"
  exit 0
fi

SRC="$(mktemp -d)"
git clone https://github.com/riscv-software-src/riscv-isa-sim.git "$SRC/riscv-isa-sim"
cd "$SRC/riscv-isa-sim"
git checkout "$SPIKE_COMMIT"
git submodule update --init --depth 1
mkdir build && cd build
../configure --prefix="$PREFIX"
make -j"$(nproc)"
make install
echo "OK: $PREFIX/bin/spike"
echo "PATH に追加してください:  export PATH=\"$PREFIX/bin:\$PATH\""
