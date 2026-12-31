"""Pipeline hazard tests: forwarding, load-use stalls, flushes and fence.i."""
import cocotb

from asm import (CSR_MSCRATCH, RAM_BASE, addi, auipc, br, csr, csrr, halt, jal, jalr, load, r,
                 store)
from test_cpu import reg, run_program

BASE = RAM_BASE


def buf():
    """x5 = BASE + 0x400."""
    return [auipc(5, 0), addi(5, 5, 0x400)]


@cocotb.test()
async def test_forwarding_distances(dut):
    prog = [addi(1, 0, 1), r("add", 2, 1, 1), r("add", 3, 2, 1), r("add", 4, 3, 2),
            addi(6, 0, 5), addi(7, 0, 0), addi(8, 0, 0), r("add", 9, 6, 6),
            halt()]
    await run_program(dut, prog, len(prog))
    for n, e in {2: 2, 3: 3, 4: 5, 9: 10}.items():
        assert await reg(dut, n) == e, f"x{n}"


@cocotb.test()
async def test_newest_value_wins(dut):
    prog = [addi(1, 0, 1), addi(1, 0, 2), r("add", 2, 1, 1), halt()]
    await run_program(dut, prog, len(prog))
    assert await reg(dut, 2) == 4


@cocotb.test()
async def test_load_use(dut):
    prog = buf() + [addi(1, 0, 21), store("sd", 1, 5, 0), load("ld", 2, 5, 0), r("add", 3, 2, 2),
                    load("ld", 4, 5, 0), store("sd", 4, 5, 8), load("ld", 6, 5, 8), halt()]
    await run_program(dut, prog, len(prog))
    assert await reg(dut, 3) == 42
    assert await reg(dut, 6) == 21


@cocotb.test()
async def test_load_then_branch_and_jalr(dut):
    prog = buf() + [
        addi(10, 0, 0), addi(11, 0, 0),
        auipc(1, 0), addi(1, 1, 32),            # x1 = address of "target"
        store("sd", 1, 5, 0), load("ld", 2, 5, 0),
        jalr(0, 2, 0),                          # load -> jalr
        addi(10, 0, 1), addi(10, 0, 2), addi(10, 0, 3),
        load("ld", 3, 5, 0),                    # target
        br("beq", 3, 2, 8),                     # load -> branch (taken)
        addi(11, 0, 1),
        halt()]
    await run_program(dut, prog, len(prog))
    assert await reg(dut, 10) == 0
    assert await reg(dut, 11) == 0


@cocotb.test()
async def test_flushed_instructions_have_no_effect(dut):
    prog = buf() + [store("sd", 0, 5, 0), csr("csrrw", 0, CSR_MSCRATCH, 0),
                    addi(1, 0, 7), jal(0, 12), store("sd", 1, 5, 0), csr("csrrw", 0, CSR_MSCRATCH, 1),
                    load("ld", 2, 5, 0), csrr(3, CSR_MSCRATCH), halt()]
    await run_program(dut, prog, len(prog))
    assert await reg(dut, 2) == 0
    assert await reg(dut, 3) == 0


@cocotb.test()
async def test_csr_result_used_immediately(dut):
    prog = [addi(1, 0, 9), csr("csrrw", 0, CSR_MSCRATCH, 1), csrr(2, CSR_MSCRATCH),
            r("add", 3, 2, 2), halt()]
    await run_program(dut, prog, len(prog))
    assert await reg(dut, 3) == 18


@cocotb.test()
async def test_fence_i(dut):
    """Overwrite an already prefetched instruction; fence.i must make the new one run."""
    new = addi(10, 0, 2)
    prog = [auipc(5, 0),                 # 0: x5 = BASE
            load("lw", 6, 5, 28),        # 1: new instruction word (idx 7)
            store("sw", 6, 5, 16),       # 2: overwrite idx 4
            0x0000100F,                  # 3: fence.i
            addi(10, 0, 1),              # 4: replaced by "addi x10, x0, 2"
            halt(), halt(),
            new]                         # 7: data
    await run_program(dut, prog, 16)
    assert await reg(dut, 10) == 2