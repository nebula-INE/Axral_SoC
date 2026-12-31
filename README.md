# Axral_SoC

自作 64bit RISC-V SoC（RV64I + Zicsr + Zifencei、5段パイプライン、Wishbone、UART 16550互換、CLINT）。
iPad から自宅 Linux PC へリモート接続して開発する。詳細な計画は [plan.md](plan.md)。

## 確定している設計方針
- **RTL 記述言語**: SystemVerilog（Verilator / Icarus / Yosys が扱える合成可能サブセット）
- **検証 IF**: RVFI（Spike 突き合わせ、riscv-formal）
- **メモリマップ**: Spike / QEMU virt 互換（CLINT `0x0200_0000` / UART `0x1000_0000` / RAM `0x8000_0000`）
- **UART**: 16550 互換
- **バス**: Wishbone

## CPU コア（5段パイプライン）
- IF / ID / EX / MEM / WB。MEM/WB → EX のフォワーディング、ロード・CSR 直後の使用は 1 サイクル停止
- 分岐は非成立予測で EX 解決。例外・mret・CSR・fence.i は MEM で確定
- 命令・データメモリは valid/ready。`make cosim MEM_WAIT=1` のようにランダムな待ちありで検証できる

## ディレクトリ構成
| パス | 内容 |
|------|------|
| `rtl/` | RTL（SystemVerilog）。`hello/` は M1 用サンプル |
| `tb/` | テストベンチ（Verilator C++ / cocotb） |
| `sw/` | RISC-V 側のソフトウェア（Hello World など） |
| `scripts/` | セットアップ・補助スクリプト |
| `docs/` | 設計メモ |

## M1: Verilator Hello World
```bash
./scripts/setup_ubuntu.sh   # 初回のみ
make                        # lint + Hello World シミュレーション
```
`build/hello.fst` が生成される。iPad の Safari で Surfer（https://app.surfer-project.org/）を開き、この FST を読み込めば M1 完了。

## Spike とのコシミュレーション
全ての命令の実行結果（pc、レジスタ書き込み、メモリアクセス）を、RVFI トレースと Spike のコミットログで比較する。
```bash
./scripts/setup_spike.sh              # 初回のみ（Spike のビルドに十数分かかる）
export PATH="$HOME/spike/bin:$PATH"
make cosim                            # 直接テスト + ランダム 20 本
make cosim COSIM_SEEDS=200 COSIM_LEN=600   # 本数・長さを増やす
```
- 直接テスト: `tb/cosim/programs/*.S`、ランダム生成: `tb/cosim/gen_random.py`
- 不一致が出たら `tb/cocotb/cosim_build/` に ELF と Spike のログが残る
- `mip` は比較しない（Spike は CLINT のタイマーで MTIP が立つ。タイマーは 3.2 節で追加予定）

## 公式 riscv-tests
rv64ui（基本命令）と rv64mi（M-mode の特権・例外）の公式テストを、Spike と突き合わせて実行する。
```bash
bash scripts/setup_riscv_tests.sh && export RISCV_TESTS=$HOME/riscv-tests
make riscv-tests                              # 全部
make riscv-tests RISCV_TESTS_FILTER=rv64ui-p-add   # 一部だけ
```
- Spike（`--pmpregions=0 --triggers=0`、PMP とトリガーなし）が通らないテストは SKIP（`ma_data`、`pmpaddr`、`zicntr`）
- 既知の未実装: `rv64mi-p-instret_overflow`（`minstret` / `mcountinhibit`。CLINT とカウンタの追加で対応予定）

## 開発環境メモ
- 作業ファイルは必ず Linux 側のファイルシステムに置く
- 長時間ジョブは `tmux` で実行する
- 波形は VCD ではなく FST で出力する
