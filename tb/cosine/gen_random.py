#!/usr/bin/env python3
"""Random RV64I(+Zicsr) assembly program generator for Spike co-simulation.

Usage: gen_random.py SEED N_INSTRS > out.S

Conventions (must match macros.h):
  x8        data base (never written by the random body)
  x27..x31  reserved for the trap handler and the EXIT sequence
"""
import random
import sys

DEST = [1, 2, 3, 4, 5, 6, 7] + list(range(9, 27))
SRC = DEST + [0, 8]

R_OPS = ["add", "sub", "sll", "slt", "sltu", "xor", "srl", "sra", "or", "and"]
RW_OPS = ["addw", "subw", "sllw", "srlw", "sraw"]
I_OPS = ["addi", "slti", "sltiu", "xori", "ori", "andi"]
SH_OPS = ["slli", "srli", "srai"]
SHW_OPS = ["slliw", "srliw", "sraiw"]
LOADS = {"lb": 1, "lh": 2, "lw": 4, "ld": 8, "lbu": 1, "lhu": 2, "lwu": 4}
STORES = {"sb": 1, "sh": 2, "sw": 4, "sd": 8}
BRANCHES = ["beq", "bne", "blt", "bge", "bltu", "bgeu"]
CSR_RR = ["csrrw", "csrrs", "csrrc"]
CSR_RI = ["csrrwi", "csrrsi", "csrrci"]
TRAPS = ["ecall", "ebreak", ".word 0xFFFFFFFF", ".word 0x00000000",
         "csrrw x{d}, 0x7c0, x{s}", "csrrw x0, mhartid, x{s}", "csrrsi x{d}, mhartid, 1"]


class Gen:
    def __init__(self, seed):
        self.rng = random.Random(seed)
        self.lines = []
        self.label = 0

    def d(self):
        return self.rng.choice(DEST)

    def s(self):
        return self.rng.choice(SRC)

    def emit(self, text):
        self.lines.append("    " + text)

    def new_label(self):
        self.label += 1
        return f".L{self.label}"

    def alu(self):
        r = self.rng
        k = r.randrange(10)
        if k < 4:
            self.emit(f"{r.choice(R_OPS)} x{self.d()}, x{self.s()}, x{self.s()}")
        elif k < 5:
            self.emit(f"{r.choice(RW_OPS)} x{self.d()}, x{self.s()}, x{self.s()}")
        elif k < 7:
            self.emit(f"{r.choice(I_OPS)} x{self.d()}, x{self.s()}, {r.randrange(-2048, 2048)}")
        elif k < 8:
            self.emit(f"{r.choice(SH_OPS)} x{self.d()}, x{self.s()}, {r.randrange(64)}")
        elif k < 9:
            self.emit(f"{r.choice(SHW_OPS)} x{self.d()}, x{self.s()}, {r.randrange(32)}")
        else:
            self.emit(f"addiw x{self.d()}, x{self.s()}, {r.randrange(-2048, 2048)}")

    def upper(self):
        op = self.rng.choice(["lui", "auipc"])
        self.emit(f"{op} x{self.d()}, {self.rng.randrange(1 << 20)}")

    def mem(self, misalign_ok=True):
        r = self.rng
        if r.random() < 0.5:
            name, size = r.choice(list(LOADS.items()))
            reg = f"x{self.d()}"
        else:
            name, size = r.choice(list(STORES.items()))
            reg = f"x{self.s()}"
        off = r.randrange(0, 2048 // size) * size
        if misalign_ok and size > 1 and r.random() < 0.06:
            off = min(off + r.randrange(1, size), 2047)
        self.emit(f"{name} {reg}, {off}(x8)")

    def filler(self, n):
        for _ in range(n):
            self.alu()

    def branch(self):
        lab = self.new_label()
        self.emit(f"{self.rng.choice(BRANCHES)} x{self.s()}, x{self.s()}, {lab}")
        self.filler(self.rng.randrange(0, 4))
        self.lines.append(f"{lab}:")

    def jump(self):
        lab = self.new_label()
        if self.rng.random() < 0.5:
            self.emit(f"jal x{self.d()}, {lab}")
        else:
            tmp = self.d()
            self.emit(f"la x{tmp}, {lab}")
            self.emit(f"jalr x{self.d()}, 0(x{tmp})")
        self.filler(self.rng.randrange(0, 3))
        self.lines.append(f"{lab}:")

    def csr(self):
        r = self.rng
        k = r.randrange(4)
        if k == 0:
            self.emit(f"{r.choice(CSR_RR)} x{self.d()}, mscratch, x{self.s()}")
        elif k == 1:
            self.emit(f"{r.choice(CSR_RI)} x{self.d()}, mscratch, {r.randrange(32)}")
        elif k == 2:
            self.emit(f"csrr x{self.d()}, mscratch")
        else:
            self.emit(f"csrr x{self.d()}, {r.choice(['misa', 'mhartid', 'mstatus', 'mepc', 'mcause', 'mtval', 'mtvec', 'mie'])}")

    def trap(self):
        self.emit(self.rng.choice(TRAPS).format(d=self.d(), s=self.s()))

    def body_instr(self):
        k = self.rng.randrange(100)
        if k < 40:
            self.alu()
        elif k < 46:
            self.upper()
        elif k < 66:
            self.mem()
        elif k < 80:
            self.branch()
        elif k < 85:
            self.jump()
        elif k < 93:
            self.csr()
        else:
            self.trap()


def generate(seed, n):
    g = Gen(seed)
    r = g.rng
    g.lines += ['#include "macros.h"', "", "    .section .text", "    .globl _start", "_start:",
                "    la   x5, trap_handler", "    csrw mtvec, x5", "    la   x8, data_area"]
    for reg in DEST:
        g.emit(f"li x{reg}, {r.getrandbits(64)}")
    for _ in range(n):
        g.body_instr()
    g.lines += ["", "    EXIT", "", "    TRAP_HANDLER", "", "    .section .data", "    .align 3", "data_area:"]
    for _ in range(256):
        g.lines.append(f"    .dword {r.getrandbits(64)}")
    g.lines += ["", "    TOHOST_SECTION", ""]
    return "\n".join(g.lines)


if __name__ == "__main__":
    print(generate(int(sys.argv[1]), int(sys.argv[2])))
