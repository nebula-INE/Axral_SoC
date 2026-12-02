#!/usr/bin/env bash
# 公式 riscv-tests を取得する（ビルドは不要。テストはこのリポジトリのツールで直接コンパイルする）。
# 使い方: bash scripts/setup_riscv_tests.sh
# 完了後:  export RISCV_TESTS=$HOME/riscv-tests   （~/.bashrc に追記しておくと楽）
set -euo pipefail

RISCV_TESTS_COMMIT=fbf2e99730936310d54ed356467d2178d05d3328
DEST="${RISCV_TESTS:-$HOME/riscv-tests}"

if [ -f "$DEST/env/p/link.ld" ]; then
  echo "riscv-tests は取得済み: $DEST"
  exit 0
fi

git clone https://github.com/riscv-software-src/riscv-tests.git "$DEST"
cd "$DEST"
git checkout "$RISCV_TESTS_COMMIT"
git submodule update --init --depth 1
echo "OK: $DEST"
echo "環境変数を設定してください:  export RISCV_TESTS=$DEST"
