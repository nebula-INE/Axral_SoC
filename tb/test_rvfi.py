"""Checks of the RVFI trace format (no Spike needed)."""
import cocotb
from cocotb.clock import Clock
from cocotb.triggers import FallingEdge, RisingEdge

from asm import ECALL, RAM_BASE, addi, auipc, br, load, lui, store

BASE = RAM_BASE
FIELDS = ["order", "trap", "insn", "rs1_addr", "rs2_addr", "rs1_rdata", "rs2_rdata", "rd_addr",
          "rd_wdata", "pc_rdata", "pc_wdata", "mem_addr", "mem_rmask", "mem_wmask", "mem_wdata"]


async def run_and_trace(dut, words, n):
    clock = cocotb.start_soon(Clock(dut.clk, 10, units="ns").start())
    dut.rst_n.value = 0
    dut.load_we.value = 0
    dut.dbg_reg_addr.value = 0
    dut.dbg_mem_idx.value = 0
    await RisingEdge(dut.clk)
    for idx, w in enumerate(words):
        dut.load_we.value = 1
        dut.load_addr.value = idx
        dut.load_data.value = w
        await RisingEdge(dut.clk)
    dut.load_we.value = 0
    dut.rst_n.value = 1
    trace = []
    while len(trace) < n:
        await FallingEdge(dut.clk)
        if int(dut.rvfi_valid.value):
            trace.append({f: int(getattr(dut, "rvfi_" + f).value) for f in FIELDS})
    clock.kill()
    return trace


@cocotb.test()
async def test_rvfi_fields(dut):
    prog = [addi(1, 0, 42),                 # 0
            lui(2, 0x12345),                # 1
            auipc(5, 0),                    # 2: x5 = BASE + 8
            addi(5, 5, 0x7F0),              # 3: x5 = BASE + 0x7F8
            store("sd", 1, 5, 0),           # 4
            load("lw", 3, 5, 0),            # 5
            store("sb", 1, 5, 3),           # 6
            br("beq", 0, 0, 8),             # 7: taken, skips idx 8
            addi(9, 0, 1),                  # 8 (skipped)
            ECALL]                          # 9: trap, mtvec = 0 at reset
    t = await run_and_trace(dut, prog, 9)

    assert [r["order"] for r in t] == list(range(9)), "rvfi_order must count up by 1"
    assert all(r["trap"] == 0 for r in t[:8]) and t[8]["trap"] == 1

    r = t[0]  # addi x1, x0, 42
    assert (r["pc_rdata"], r["pc_wdata"], r["insn"]) == (BASE, BASE + 4, prog[0])
    assert (r["rd_addr"], r["rd_wdata"]) == (1, 42)
    assert (r["rs1_addr"], r["rs2_addr"], r["mem_rmask"], r["mem_wmask"]) == (0, 0, 0, 0)

    r = t[1]  # lui reads no register
    assert (r["rd_addr"], r["rd_wdata"], r["rs1_addr"], r["rs2_addr"]) == (2, 0x12345000, 0, 0)

    r = t[3]  # addi x5, x5, 0x7F0 reads rs1 only
    assert (r["rs1_addr"], r["rs2_addr"], r["rs1_rdata"]) == (5, 0, BASE + 8)
    assert (r["rd_addr"], r["rd_wdata"]) == (5, BASE + 0x7F8)

    r = t[4]  # sd x1, 0(x5)
    assert (r["rs1_addr"], r["rs2_addr"], r["rs2_rdata"]) == (5, 1, 42)
    assert r["rd_addr"] == 0 and r["rd_wdata"] == 0
    assert (r["mem_addr"], r["mem_wmask"], r["mem_rmask"], r["mem_wdata"]) == (BASE + 0x7F8, 0xFF, 0, 42)

    r = t[5]  # lw x3, 0(x5)
    assert (r["mem_addr"], r["mem_rmask"], r["mem_wmask"]) == (BASE + 0x7F8, 0x0F, 0)
    assert (r["rd_addr"], r["rd_wdata"]) == (3, 42)

    r = t[6]  # sb x1, 3(x5): byte lane 3
    assert (r["mem_addr"], r["mem_wmask"]) == (BASE + 0x7F8, 0x08)
    assert (r["mem_wdata"] >> 24) & 0xFF == 42

    r = t[7]  # taken branch skips one instruction
    assert (r["pc_rdata"], r["pc_wdata"]) == (BASE + 28, BASE + 36)

    r = t[8]  # ecall: trap with no side effects, next pc = mtvec (0 at reset)
    assert (r["pc_rdata"], r["pc_wdata"]) == (BASE + 36, 0)
    assert (r["rd_addr"], r["mem_rmask"], r["mem_wmask"]) == (0, 0, 0)
