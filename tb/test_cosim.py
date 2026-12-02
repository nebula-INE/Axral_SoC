"""Co-simulation against Spike: compare every retired instruction (RVFI) with Spike's commit log.

Needs 'spike' and riscv64-unknown-elf-gcc; the tests are skipped when they are missing.
Run with:  make cosim
Number of random programs: COSIM_SEEDS (default 20), length: COSIM_LEN (default 400).
"""
import os
import random
import sys
from pathlib import Path

import cocotb

from cosim_lib import COSIM_DIR, build_program, compare, parse_spike_log, run_dut, run_spike, tools_available

sys.path.insert(0, str(COSIM_DIR))
import gen_random  # noqa: E402

HAVE_TOOLS = tools_available()
SEEDS = int(os.environ.get("COSIM_SEEDS", "20"))
LENGTH = int(os.environ.get("COSIM_LEN", "400"))


def cosim_one(dut, src: Path, name: str):
    elf, words, tohost = build_program(src, name)
    spike_trace = parse_spike_log(run_spike(elf, name), tohost)
    assert spike_trace, f"{name}: empty Spike trace"
    return words, spike_trace


async def check(dut, src: Path, name: str):
    words, spike_trace = cosim_one(dut, src, name)
    dut_trace, traps = await run_dut(dut, words, len(spike_trace))
    compare(dut_trace, spike_trace, name)
    dut._log.info(f"{name}: {len(spike_trace)} instructions match Spike ({traps} traps)")


@cocotb.test(skip=not HAVE_TOOLS)
async def test_cosim_directed(dut):
    """Hand-written programs in tb/cosim/programs/*.S."""
    for src in sorted((COSIM_DIR / "programs").glob("*.S")):
        await check(dut, src, src.stem)


@cocotb.test(skip=not HAVE_TOOLS)
async def test_cosim_random(dut):
    """Random programs (fixed seeds, so failures are reproducible)."""
    from cosim_lib import BUILD_DIR
    BUILD_DIR.mkdir(parents=True, exist_ok=True)
    for seed in range(1, SEEDS + 1):
        src = BUILD_DIR / f"random_{seed}.S"
        src.write_text(gen_random.generate(seed, LENGTH))
        await check(dut, src, f"random_{seed}")
