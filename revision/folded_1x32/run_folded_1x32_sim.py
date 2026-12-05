#!/usr/bin/env python3
"""Compile and run 9-case golden XSim verification for 1x32 Folded zero-pad NTT."""
from __future__ import annotations

import json
import os
import re
import shutil
import subprocess
from pathlib import Path

def _find_vivado_bin() -> Path:
    import os, shutil
    env_v = os.environ.get('VIVADO_BIN')
    if env_v:
        return Path(env_v)
    which_v = shutil.which('vivado') or shutil.which('xvlog')
    if which_v:
        return Path(which_v).resolve().parent
    return Path('vivado_bin_not_set')

SCRATCH = Path(__file__).resolve().parents[2]
REPO = Path(__file__).resolve().parents[2]
EXP = Path(__file__).resolve().parent
COMMON_INC = Path(__file__).resolve().parent.parent / 'common_timing'
VBIN = _find_vivado_bin()


def run_cmd(cmd: list[str] | str, cwd: Path, log_file: Path, shell: bool = False) -> None:
    with log_file.open("w", encoding="utf-8") as lf:
        p = subprocess.run(cmd, cwd=cwd, stdout=lf, stderr=subprocess.STDOUT, text=True, shell=shell)
    if p.returncode != 0:
        tail = "\n".join(log_file.read_text(errors="replace").splitlines()[-40:])
        cstr = cmd if isinstance(cmd, str) else " ".join(cmd)
        raise RuntimeError(f"Failed ({p.returncode}): {cstr}\n{tail}")


def main() -> None:
    # Create tb_folded_1x32.sv from tb_folded_1x16.sv
    tb16 = (Path(__file__).resolve().parent.parent / "folded_1x16" / "tb_folded_1x16.sv").read_text(encoding="utf-8")
    tb32 = (
        tb16.replace("module tb_folded_1x16", "module tb_folded_1x32")
        .replace("ntt46_zero_pad_p520_n1024_1x16_folded_local_core", "ntt46_zero_pad_p520_n1024_1x32_folded_local_core")
        .replace("FOLDED_1X16", "FOLDED_1X32")
        .replace("folded_1x16", "folded_1x32")
    )
    tb32_path = EXP / "tb_folded_1x32.sv"
    tb32_path.write_text(tb32, encoding="utf-8")

    work = EXP / "work_sim"
    work.mkdir(parents=True, exist_ok=True)
    rom_dst = work / "rom"
    if rom_dst.exists():
        shutil.rmtree(rom_dst)
    shutil.copytree(REPO / "baselines" / "parallel_zero_pad" / "rom", rom_dst)

    pzp_rtl = REPO / "baselines" / "parallel_zero_pad" / "rtl"
    sources = [
        pzp_rtl / "fact_k520193_alias" / "ntt46_mrec_params_pkg.sv",
        pzp_rtl / "fact_k520193_alias" / "ntt46_mrec_arith_pkg.sv",
        pzp_rtl / "ntt46_mrec_modmul_pipe.sv",
        pzp_rtl / "ntt46_mrec_modmul_j_pipe.sv",
        pzp_rtl / "ntt46_mrec_word_store.sv",
        pzp_rtl / "ntt46_mrec_direct_input_channel_store.sv",
        pzp_rtl / "ntt46_mrec_radix4_slot32_store_sameaddr.sv",
        pzp_rtl / "ntt46_mrec_radix4_twiddle32_rom.sv",
        pzp_rtl / "ntt46_mrec_radix4_transpose_writer32_n1024.sv",
        pzp_rtl / "ntt46_mrec_radix4_bidir_bfly_lane_pipe.sv",
        pzp_rtl / "ntt46_mrec_radix4_bidir_lane32_group.sv",
        pzp_rtl / "ntt46_mrec_radix4_bidir_step32_n1024.sv",
        pzp_rtl / "ntt46_mrec_radix4_bidir_core_n1024.sv",
        pzp_rtl / "ntt46_mrec_spectral_mac32_pipe.sv",
        EXP / "rtl" / "ntt46_zero_pad_p520_n1024_1x32_folded_local_core.sv",
        tb32_path,
    ]
    flist = work / "sources.f"
    flist.write_text("\n".join(s.as_posix() for s in sources) + "\n", encoding="utf-8")

    xvlog = str(VBIN / ("xvlog.bat" if os.name == "nt" else "xvlog"))
    xelab = str(VBIN / ("xelab.bat" if os.name == "nt" else "xelab"))
    xsim = str(VBIN / ("xsim.bat" if os.name == "nt" else "xsim"))

    run_cmd([xvlog, "-sv", "-i", COMMON_INC.as_posix(), "-f", flist.as_posix()], work, work / "xvlog.log")

    cases = [
        (1, 511, 6), (2, 511, 6), (4, 511, 6),
        (1, 1, 6), (2, 256, 6), (4, 1, 6),
        (4, 256, 0), (4, 511, 1), (4, 511, 2),
    ]
    results = []
    for cin, nh, pat in cases:
        snap = f"sim_c{cin}_nh{nh}_p{pat}"
        xelab_cmd = (
            f'"{xelab}" -timescale 1ns/1ps tb_folded_1x32 '
            f'-generic_top "DUT_CIN={cin}" '
            f'-generic_top "DUT_NH={nh}" '
            f'-generic_top "DUT_PATTERN={pat}" '
            f'-s {snap}'
        )
        run_cmd(xelab_cmd, work, work / f"xelab_{snap}.log", shell=True)
        sim_log = work / f"xsim_{snap}.log"
        run_cmd([xsim, snap, "-runall"], work, sim_log)
        txt = sim_log.read_text(errors="replace")
        if "FOLDED_1X32_TB_PASS" not in txt:
            raise RuntimeError(f"Case {snap} failed:\n{txt[-1500:]}")
        tline = [l.strip() for l in txt.splitlines() if "TIMING_LOG" in l][-1]
        kv = dict(re.findall(r"([a-zA-Z0-9_]+)=([^\s|]+)", tline))
        kv["cin"] = cin
        kv["nh"] = nh
        kv["pat"] = pat
        results.append(kv)
        print(f"PASS {snap}: {tline}")

    (EXP / "sim_results_1x32.json").write_text(json.dumps(results, indent=2), encoding="utf-8")
    print(f"\nALL {len(results)}/9 1x32 Folded cases PASSED (0 mismatches)!")


if __name__ == "__main__":
    main()
