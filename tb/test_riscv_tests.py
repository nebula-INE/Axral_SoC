"""Run the official riscv-tests (rv64ui-p-*, rv64mi-p-*) on the CPU and compare with Spike.

Needs spike, riscv64-unknown-elf-gcc and a checkout of riscv-tests (with its 'env' submodule):
  export RISCV_TESTS=$HOME/riscv-tests      # see scripts/setup_riscv_tests.sh
  make riscv-tests

For every test, Spike is the reference:
  - if Spike itself fails the test in this configuration (e.g. misaligned access support is needed),
    the test is reported as SKIPPED and not compared;
  - otherwise the CPU must retire exactly the same instructions as Spike and reach the same pass
    value (tohost == 1).
Select a subset with RISCV_TESTS_FILTER (substring, e.g. "rv64ui-p-add").
"""
import os
from pathlib import Path

import cocotb

from cosim_lib import (build_program, compare, parse_spike_log, run_dut, run_spike_raw,
                       tools_available)

TESTS_DIR = os.environ.get("RISCV_TESTS")
HAVE = tools_available() and TESTS_DIR and (Path(TESTS_DIR) / "env" / "p" / "link.ld").exists()
SUITES = ["rv64ui", "rv64mi"]
FILTER = os.environ.get("RISCV_TESTS_FILTER", "")

# Tests that Spike passes but that need features this CPU does not have yet.
# They are reported as skipped, never silently ignored.
KNOWN_GAPS = {
    "rv64mi-p-instret_overflow": "needs minstret/mcountinhibit (to be added with the CLINT/counters)",
}


@cocotb.test(skip=not HAVE)
async def test_riscv_tests(dut):
    root = Path(TESTS_DIR)
    includes = [root / "env" / "p", root / "isa" / "macros" / "scalar"]
    linker = root / "env" / "p" / "link.ld"
    passed, skipped, failed = [], [], []
    for suite in SUITES:
        for src in sorted((root / "isa" / suite).glob("*.S")):
            name = f"{suite}-p-{src.stem}"
            if FILTER not in name:
                continue
            if name in KNOWN_GAPS:
                skipped.append(f"{name} (known gap: {KNOWN_GAPS[name]})")
                continue
            elf, words, tohost = build_program(src, name, includes=includes, linker=linker)
            log, rc = run_spike_raw(elf, name)
            if rc != 0:
                skipped.append(f"{name} (Spike exit {rc})")
                continue
            spike_trace = parse_spike_log(log, tohost)
            assert spike_trace and spike_trace[-1]["mem_data"] == 1, f"{name}: unexpected Spike result"
            dut_trace, traps = await run_dut(dut, words, len(spike_trace))
            try:
                compare(dut_trace, spike_trace, name)
                passed.append(name)
                dut._log.info(f"PASS {name}: {len(spike_trace)} instructions, {traps} traps")
            except AssertionError as e:
                failed.append(f"{name}: {e}")
    dut._log.info(f"riscv-tests: {len(passed)} passed, {len(skipped)} skipped, {len(failed)} failed")
    for s in skipped:
        dut._log.info(f"SKIP {s}")
    for f in failed:
        dut._log.error(f"FAIL {f}")
    assert passed, "no riscv-tests were run"
    assert not failed, f"{len(failed)} riscv-tests failed"
