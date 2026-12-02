/* 基本命令の直接テスト: ALU / メモリ / 分岐 / ジャンプ / CSR / 例外 */
#include "macros.h"

    .section .text
    .globl _start
_start:
    la    x5, trap_handler
    csrw  mtvec, x5
    la    x8, data_area

    /* ---- ALU: レジスタ-レジスタ ---- */
    li    x1, 0x123456789ABCDEF0
    li    x2, 0xFEDCBA9876543210
    li    x3, 37
    add   x4, x1, x2
    sub   x5, x1, x2
    sll   x6, x1, x3
    slt   x7, x1, x2
    sltu  x9, x1, x2
    xor   x10, x1, x2
    srl   x11, x2, x3
    sra   x12, x2, x3
    or    x13, x1, x2
    and   x14, x1, x2
    addw  x15, x1, x2
    subw  x16, x1, x2
    sllw  x17, x1, x3
    srlw  x18, x2, x3
    sraw  x19, x2, x3

    /* ---- ALU: 即値 ---- */
    addi  x20, x1, -2048
    addi  x21, x2, 2047
    slti  x22, x1, -1
    sltiu x23, x1, -1
    xori  x24, x1, 0x555
    ori   x25, x2, 0x2AA
    andi  x26, x1, 0x7FF
    slli  x4, x1, 63
    srli  x5, x2, 63
    srai  x6, x2, 5
    addiw x7, x1, 1
    slliw x9, x1, 31
    srliw x10, x2, 1
    sraiw x11, x2, 4
    lui   x12, 0x80000
    lui   x13, 0x7FFFF
    auipc x14, 0
    auipc x15, 0xFFFFF

    /* ---- メモリ: 全サイズのストアとロード ---- */
    li    x1, 0x8899AABBCCDDEEFF
    sd    x1, 0(x8)
    sw    x1, 8(x8)
    sh    x1, 16(x8)
    sb    x1, 24(x8)
    ld    x2, 0(x8)
    lw    x3, 0(x8)
    lwu   x4, 0(x8)
    lh    x5, 2(x8)
    lhu   x6, 2(x8)
    lb    x7, 7(x8)
    lbu   x9, 7(x8)
    ld    x10, 8(x8)
    ld    x11, 16(x8)
    ld    x12, 24(x8)
    sb    x1, 33(x8)
    sh    x1, 38(x8)
    sw    x1, 44(x8)
    ld    x13, 32(x8)
    ld    x14, 40(x8)

    /* ---- 分岐: 成立 / 不成立、前方 / 後方 ---- */
    li    x1, -1
    li    x2, 1
    li    x3, 0
    beq   x1, x2, 1f
    addi  x3, x3, 1
1:  bne   x1, x2, 2f
    addi  x3, x3, 2
2:  blt   x1, x2, 3f
    addi  x3, x3, 4
3:  bge   x1, x2, 4f
    addi  x3, x3, 8
4:  bltu  x1, x2, 5f
    addi  x3, x3, 16
5:  bgeu  x1, x2, 6f
    addi  x3, x3, 32
6:  li    x4, 5
    li    x5, 0
7:  add   x5, x5, x4
    addi  x4, x4, -1
    bnez  x4, 7b

    /* ---- ジャンプ ---- */
    jal   x1, 8f
    addi  x6, x0, 111
8:  la    x2, 9f
    jalr  x3, 0(x2)
    addi  x6, x0, 222
9:  la    x2, 10f
    addi  x2, x2, 1
    jalr  x4, 0(x2)
    addi  x6, x0, 333
10: nop

    /* ---- CSR 命令 ---- */
    li    x1, 0x55
    csrw  mscratch, x1
    csrr  x2, mscratch
    li    x3, 0xF0
    csrrs x4, mscratch, x3
    csrrc x5, mscratch, x3
    csrrwi x6, mscratch, 31
    csrrsi x7, mscratch, 0
    csrrci x9, mscratch, 1
    csrr  x10, mscratch
    csrr  x11, misa
    csrr  x12, mhartid
    csrr  x13, mvendorid
    csrr  x14, mstatus
    csrrsi x0, mstatus, 8
    csrr  x15, mstatus
    csrrci x0, mstatus, 8
    csrr  x16, mstatus
    csrr  x17, mie
    /* mip は比較しない: Spike は CLINT のタイマーで MTIP が立つが、この CPU にはまだタイマーがない（3.2 節で追加） */
    li    x1, -1
    csrw  mepc, x1
    csrr  x19, mepc
    csrw  mtvec, x1
    csrr  x20, mtvec
    la    x1, trap_handler
    csrw  mtvec, x1

    /* WARL: mie と mstatus に全ビットを書く（mie=0 の間だけ MIE を立てるので割り込みは入らない） */
    li    x1, -1
    csrw  mie, x1
    csrr  x21, mie
    csrw  mie, x0
    csrw  mstatus, x1
    csrr  x22, mstatus
    csrw  mstatus, x0
    csrr  x23, mstatus
    csrr  x24, mie

    /* トリガー CSR（スタブ）: 書き込みは無視され、常に 0。tcontrol は存在しない */
    li    x1, -1
    csrw  tselect, x1
    csrr  x25, tselect
    csrw  tdata1, x1
    csrr  x26, tdata1
    csrw  tdata2, x1
    csrr  x25, tdata2
    csrr  x26, tdata3
    csrr  x25, 0x7a4
    csrr  x26, 0x7a5

    /* ---- 例外: ecall / ebreak / 不正命令 ---- */
    li    x1, 1
    ecall
    addi  x1, x1, 1
    ebreak
    addi  x1, x1, 1
    .word 0xFFFFFFFF
    addi  x1, x1, 1
    .word 0x00000000
    addi  x1, x1, 1

    /* ---- 例外: CSR の不正アクセス ---- */
    csrrw x2, 0x7C0, x1
    csrrw x0, mhartid, x1
    csrrsi x3, mhartid, 1
    csrr  x4, mhartid

    /* ---- 例外: ミスアライン ---- */
    li    x2, 77
    lw    x2, 1(x8)
    lh    x3, 3(x8)
    ld    x4, 4(x8)
    sw    x1, 2(x8)
    sh    x1, 1(x8)
    sd    x1, 6(x8)
    ld    x5, 0(x8)

    /* ---- 例外: ミスアラインなジャンプ ---- */
    li    x1, 99
    auipc x5, 0
    addi  x5, x5, 0x40
    jalr  x1, 2(x5)
    jal   x1, . + 2
    beq   x0, x0, . + 2
    li    x6, 1
    bne   x6, x6, . + 2

    EXIT

    TRAP_HANDLER

    .section .data
    .align 3
data_area:
    .dword 0x0123456789ABCDEF, 0xFEDCBA9876543210, 0x1111111122222222, 0x3333333344444444
    .dword 0x5555555566666666, 0x7777777788888888, 0x99999999AAAAAAAA, 0xBBBBBBBBCCCCCCCC
    .space 1024

    TOHOST_SECTION
