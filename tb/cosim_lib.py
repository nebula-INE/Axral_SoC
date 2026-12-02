"""Helpers for Spike co-simulation: build programs, run Spike, parse its commit log, compare."""
import os
import re
import shutil
import subprocess
from pathlib import Path

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import FallingEdge, RisingEdge

COSIM_DIR = (Path(__file__).resolve().parent / ".." / "cosim").resolve()
BUILD_DIR = Path(os.environ.get("COSIM_BUILD", Path(__file__).resolve().parent / "cosim_build"))
GCC = os.environ.get("RISCV_GCC", "riscv64-unknown-elf-gcc")
OBJCOPY = os.environ.get("RISCV_OBJCOPY", "riscv64-unknown-elf-objcopy")
NM = os.environ.get("RISCV_NM", "riscv64-unknown-elf-nm")
SPIKE = os.environ.get("SPIKE", "spike")
RAM_BASE = 0x80000000
RAM_SIZE = 0x8000
ISA = "rv64i_zicsr_zifencei"


def tools_available():
    return all(shutil.which(t) for t in (GCC, OBJCOPY, NM, SPIKE))


def _run(cmd, **kw):
    try:
        return subprocess.run(cmd, check=True, capture_output=True, text=True, **kw)
    except subprocess.CalledProcessError as e:
        raise RuntimeError(f"command failed: {' '.join(cmd)}\n{e.stderr}") from None


def build_program(src: Path, name: str, includes=None, linker=None):
    """Assemble and link src. Returns (elf path, list of 32-bit words, tohost address)."""
    BUILD_DIR.mkdir(parents=True, exist_ok=True)
    elf = BUILD_DIR / f"{name}.elf"
    binf = BUILD_DIR / f"{name}.bin"
    includes = [COSIM_DIR] if includes is None else includes
    linker = COSIM_DIR / "link.ld" if linker is None else linker
    _run([GCC, f"-march={ISA}", "-mabi=lp64", "-mcmodel=medany", "-nostdlib", "-nostartfiles",
          "-static", "-fvisibility=hidden", *[f"-I{d}" for d in includes], f"-Wl,-T,{linker}",
          "-x", "assembler-with-cpp", str(src), "-o", str(elf)])
    _run([OBJCOPY, "-O", "binary", str(elf), str(binf)])
    data = binf.read_bytes()
    data += b"\0" * (-len(data) % 4)
    assert len(data) <= RAM_SIZE, f"{name}: program is larger than the RAM ({len(data)} bytes)"
    words = [int.from_bytes(data[k:k + 4], "little") for k in range(0, len(data), 4)]
    tohost = None
    for line in _run([NM, str(elf)]).stdout.splitlines():
        parts = line.split()
        if len(parts) == 3 and parts[2] == "tohost":
            tohost = int(parts[0], 16)
    assert tohost is not None, "symbol 'tohost' not found"
    return elf, words, tohost


_COMMIT = re.compile(r"^core\s+\d+:\s+(\d)\s+0x([0-9a-fA-F]+)\s+\(0x([0-9a-fA-F]+)\)\s*(.*)$")


def run_spike_raw(elf: Path, name: str):
    """Run Spike with commit logging. Returns (log path, exit code)."""
    log = BUILD_DIR / f"{name}.spike.log"
    cmd = [SPIKE, f"--isa={ISA}", "--priv=m", "--pmpregions=0", "--triggers=0", f"-m{RAM_BASE:#x}:{RAM_SIZE:#x}", "--log-commits", str(elf)]
    with open(log, "w") as f:
        proc = subprocess.run(cmd, stderr=f, stdout=subprocess.DEVNULL, timeout=120)
    return log, proc.returncode


def run_spike(elf: Path, name: str):
    """Like run_spike_raw, but the program must exit with 0. Returns the log path."""
    log, rc = run_spike_raw(elf, name)
    assert rc == 0, f"Spike exited with {rc} (see {log})"
    return log


def parse_spike_log(path: Path, tohost: int):
    """Committed instructions in RAM, up to and including the store to tohost."""
    commits = []
    for line in path.read_text().splitlines():
        m = _COMMIT.match(line)
        if not m:
            continue  # exception lines, tval lines, ...
        pc = int(m.group(2), 16)
        if pc < RAM_BASE:
            continue  # Spike's boot ROM
        rec = {"pc": pc, "insn": int(m.group(3), 16), "rd": None, "rd_val": None,
               "mem_addr": None, "mem_data": None}
        toks = m.group(4).split()
        k = 0
        while k < len(toks):
            t = toks[k]
            if re.fullmatch(r"x\d+", t):
                rec["rd"], rec["rd_val"] = int(t[1:]), int(toks[k + 1], 16)
                k += 2
            elif t == "mem":
                rec["mem_addr"] = int(toks[k + 1], 16)
                k += 2
                if k < len(toks) and toks[k].startswith("0x"):
                    rec["mem_data"] = int(toks[k], 16)
                    k += 1
            elif k + 1 < len(toks):
                k += 2  # CSR / FP / vector entries: name and value
            else:
                k += 1
        commits.append(rec)
        if rec["mem_data"] is not None and rec["mem_addr"] == tohost:
            break
    return commits


def _val(sig):
    v = sig.value
    assert v.is_resolvable, f"{sig._name} contains X/Z ({v})"
    return int(v)


def sample_rvfi(dut):
    """Read the RVFI outputs of the current cycle."""
    return {
        "order": _val(dut.rvfi_order), "trap": _val(dut.rvfi_trap), "pc": _val(dut.rvfi_pc_rdata),
        "pc_next": _val(dut.rvfi_pc_wdata), "insn": _val(dut.rvfi_insn),
        "rd": _val(dut.rvfi_rd_addr), "rd_val": _val(dut.rvfi_rd_wdata),
        "mem_addr": _val(dut.rvfi_mem_addr), "rmask": _val(dut.rvfi_mem_rmask),
        "wmask": _val(dut.rvfi_mem_wmask), "mem_wdata": _val(dut.rvfi_mem_wdata),
    }


def _mem_access(d):
    """(exact address, store data or None) of a DUT commit, or None if it has no memory access."""
    mask = d["wmask"] or d["rmask"]
    if not mask:
        return None
    low = (mask & -mask).bit_length() - 1
    nbytes = bin(mask).count("1")
    addr = d["mem_addr"] + low
    if d["wmask"]:
        return addr, (d["mem_wdata"] >> (8 * low)) & ((1 << (8 * nbytes)) - 1)
    return addr, None


def _reads_implementation_id(insn):
    """CSR read of mvendorid/marchid/mimpid: the value is chosen by each implementation."""
    return (insn & 0x7F) == 0x73 and ((insn >> 12) & 7) != 0 and (insn >> 20) in (0xF11, 0xF12, 0xF13)


def compare(dut_trace, spike_trace, name):
    """Compare commits one by one. Raises AssertionError with context on the first mismatch."""
    assert len(dut_trace) >= len(spike_trace), (
        f"{name}: DUT retired only {len(dut_trace)} instructions, Spike {len(spike_trace)}")
    for k, s in enumerate(spike_trace):
        d = dut_trace[k]
        problems = []
        if d["pc"] != s["pc"]:
            problems.append(f"pc: dut {d['pc']:#x} spike {s['pc']:#x}")
        if d["insn"] != s["insn"]:
            problems.append(f"insn: dut {d['insn']:#010x} spike {s['insn']:#010x}")
        exp_rd = s["rd"] or 0
        exp_val = s["rd_val"] if exp_rd else 0
        if d["rd"] != exp_rd:
            problems.append(f"rd: dut x{d['rd']} spike x{exp_rd}")
        elif exp_rd and d["rd_val"] != exp_val and not _reads_implementation_id(s["insn"]):
            problems.append(f"x{exp_rd}: dut {d['rd_val']:#x} spike {exp_val:#x}")
        acc = _mem_access(d)
        if s["mem_addr"] is None:
            if acc is not None:
                problems.append(f"unexpected memory access at {acc[0]:#x}")
        elif acc is None:
            problems.append(f"missing memory access (spike {s['mem_addr']:#x})")
        else:
            if acc[0] != s["mem_addr"]:
                problems.append(f"mem addr: dut {acc[0]:#x} spike {s['mem_addr']:#x}")
            if s["mem_data"] is not None and acc[1] != s["mem_data"]:
                got = "load" if acc[1] is None else f"{acc[1]:#x}"
                problems.append(f"store data: dut {got} spike {s['mem_data']:#x}")
        if problems:
            ctx = "\n".join(
                f"    [{j}] pc={spike_trace[j]['pc']:#x} insn={spike_trace[j]['insn']:#010x}"
                for j in range(max(0, k - 4), k))
            raise AssertionError(
                f"{name}: mismatch at commit #{k} (pc={s['pc']:#x}, insn={s['insn']:#010x})\n  "
                + "; ".join(problems) + f"\n  preceding commits:\n{ctx}")


async def run_dut(dut, words, n_commits):
    """Load the program, release reset and collect the retired (non-trapping) instructions."""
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

    trace, traps = [], 0
    for _ in range(4 * n_commits + 500):
        await FallingEdge(dut.clk)
        if int(dut.rvfi_valid.value):
            rec = sample_rvfi(dut)
            if rec["trap"]:
                traps += 1
            else:
                trace.append(rec)
                if len(trace) >= n_commits:
                    break
    clock.kill()
    return trace, traps
