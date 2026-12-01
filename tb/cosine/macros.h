#ifndef COSIM_MACROS_H
#define COSIM_MACROS_H

/* Spike の HTIF 終了通知（tohost に 1 を書く）。x28/x29 を使う。
 * 自作 CPU では単なるメモリ書き込みで、その後は無限ループになる。 */
#define EXIT          \
    la   x28, tohost; \
    li   x29, 1;      \
    sd   x29, 0(x28); \
1:  j    1b

/* tohost / fromhost（Spike が ELF のシンボルから探す） */
#define TOHOST_SECTION                     \
    .section .tohost, "aw", @progbits;     \
    .align 6;                              \
    .globl tohost;                         \
tohost:   .dword 0;                        \
    .align 6;                              \
    .globl fromhost;                       \
fromhost: .dword 0

/* 例外ハンドラ: mcause/mtval/mepc を x29/x30/x28 に読み、mepc+4 へ戻る */
#define TRAP_HANDLER        \
trap_handler:               \
    csrr x29, mcause;       \
    csrr x30, mtval;        \
    csrr x28, mepc;         \
    addi x28, x28, 4;       \
    csrw mepc, x28;         \
    mret

#endif
