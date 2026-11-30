"""
Universal multi-GPU Windows verification suite for unlocked NVIDIA CMP 170HX cards (10DE:20C2 / 10DE:2082).

Automatically discovers EVERY installed CMP 170HX card across ANY PCIe bus/slot/width (zero hardcoded BDFs or indices):
  1. Queries nvidia-smi for VRAM, PCIe Gen/Width, GSP firmware version, clocks, temperature, and power.
  2. Verifies CUDA properties (SM count, bus width, L2 cache, usable VRAM) per card.
  3. Benchmarks FP32, FP64, FP16 GEMM TFLOPS, HBM2e D2D bandwidth, and Pinned PCIe H2D/D2H bandwidth.
  4. With --vram-test, runs a pure CUDA device-memory 2-pattern integrity test filling almost all free VRAM
     (with zero managed memory / host fallback) to detect bank aliasing or bit errors.
"""
import argparse
import csv
import io
import subprocess
import sys
import time

import numpy as np
import cupy as cp


CMP_DEVICE_IDS = {"0X20C210DE", "0X208210DE"}


def discover_cmp_gpus():
    raw = subprocess.check_output(
        [
            "nvidia-smi",
            "--query-gpu=index,pci.bus_id,pci.device_id,name,driver_version,memory.total,memory.free,"
            "pcie.link.gen.current,pcie.link.gen.max,pcie.link.width.current,clocks.sm,clocks.mem,"
            "power.draw,temperature.gpu",
            "--format=csv,noheader",
        ],
        text=True,
    )
    gpus = []
    for row in csv.reader(io.StringIO(raw)):
        if len(row) < 14:
            continue
        fields = [f.strip() for f in row]
        dev_id = fields[2].upper()
        if dev_id in CMP_DEVICE_IDS:
            gpus.append(
                {
                    "smi_index": int(fields[0]),
                    "bus_id": fields[1],
                    "device_id": dev_id,
                    "name": fields[3],
                    "driver": fields[4],
                    "mem_total": fields[5],
                    "mem_free": fields[6],
                    "gen_cur": fields[7],
                    "gen_max": fields[8],
                    "width_cur": fields[9],
                    "clk_sm": fields[10],
                    "clk_mem": fields[11],
                    "power": fields[12],
                    "temp": fields[13],
                }
            )
    return gpus


def normalize_bdf(bdf):
    parts = bdf.strip().lower().split(":")
    if len(parts) == 3:
        return f"{int(parts[0], 16):04x}:{parts[1]}:{parts[2]}"
    return bdf.strip().lower()


def find_cuda_ordinal(target_bdf):
    want = normalize_bdf(target_bdf)
    for i in range(cp.cuda.runtime.getDeviceCount()):
        bus = cp.cuda.runtime.deviceGetPCIBusId(i)
        if isinstance(bus, bytes):
            bus = bus.decode()
        if normalize_bdf(bus) == want:
            return i
    return None


def get_gsp_version(smi_index):
    out = subprocess.check_output(["nvidia-smi", "-i", str(smi_index), "-q"], text=True)
    for line in out.splitlines():
        if "GSP Firmware Version" in line:
            return line.split(":", 1)[1].strip()
    return "Unknown"


def verify_card(gpu, vram_test, reserve_gib):
    smi_idx = gpu["smi_index"]
    bdf = gpu["bus_id"]
    print("=" * 72)
    print(f"GPU #{smi_idx} | BDF={bdf} | ID={gpu['device_id']} | Driver={gpu['driver']}")
    print(f"  nvidia-smi VRAM : {gpu['mem_total']} total ({gpu['mem_free']} free)")
    print(f"  PCIe Link       : Gen{gpu['gen_cur']} x{gpu['width_cur']} (max Gen{gpu['gen_max']})")
    print(f"  GSP Firmware    : {get_gsp_version(smi_idx)}")
    print(f"  Telemetry       : {gpu['temp']} C | {gpu['power']} | SM {gpu['clk_sm']} | Mem {gpu['clk_mem']}")

    cuda_idx = find_cuda_ordinal(bdf)
    if cuda_idx is None:
        print(f"  [ERROR] Could not match {bdf} to a CUDA device ordinal.")
        return False

    with cp.cuda.Device(cuda_idx):
        props = cp.cuda.runtime.getDeviceProperties(cuda_idx)
        free_b, total_b = cp.cuda.runtime.memGetInfo()
        name = props["name"].decode() if isinstance(props["name"], bytes) else props["name"]
        print(f"  CUDA Ordinal    : {cuda_idx} ({name}, CC {props['major']}.{props['minor']})")
        print(f"  Compute Units   : {props['multiProcessorCount']} SMs | {props['memoryBusWidth']}-bit | L2 {props['l2CacheSize'] // (1024 * 1024)} MiB")
        print(f"  CUDA VRAM       : {total_b / 1024**3:.3f} GiB total, {free_b / 1024**3:.3f} GiB free")

        def bench_gemm(dtype, label, n=4096, iters=8):
            a = cp.ones((n, n), dtype=dtype)
            b = cp.ones((n, n), dtype=dtype)
            for _ in range(2):
                c = a @ b
            cp.cuda.Stream.null.synchronize()
            t0 = time.perf_counter()
            for _ in range(iters):
                c = a @ b
            cp.cuda.Stream.null.synchronize()
            dt = (time.perf_counter() - t0) / iters
            tflops = (2.0 * n * n * n) / dt / 1e12
            print(f"  {label:8s} GEMM   : {dt * 1000:6.2f} ms -> {tflops:7.3f} TFLOPS")
            del a, b, c

        bench_gemm(cp.float32, "FP32", n=4096, iters=6)
        bench_gemm(cp.float64, "FP64", n=4096, iters=6)
        bench_gemm(cp.float16, "FP16", n=4096, iters=15)

        x = cp.ones(128 * 1024 * 1024, dtype=cp.float32)
        y = cp.empty_like(x)
        for _ in range(3):
            cp.copyto(y, x)
        cp.cuda.Stream.null.synchronize()
        t0 = time.perf_counter()
        for _ in range(20):
            cp.copyto(y, x)
        cp.cuda.Stream.null.synchronize()
        dt = (time.perf_counter() - t0) / 20
        print(f"  HBM2e D2D BW    : {2 * x.nbytes / dt / 1e9:7.1f} GB/s")
        del x, y

        sz = 256 * 1024 * 1024
        h_mem = cp.cuda.alloc_pinned_memory(sz)
        h_arr = np.frombuffer(h_mem, dtype=np.uint8, count=sz)
        h_arr[:] = 0x5A
        d_arr = cp.empty(sz, dtype=cp.uint8)
        d_arr.set(h_arr)
        cp.cuda.Stream.null.synchronize()
        t0 = time.perf_counter()
        for _ in range(10):
            d_arr.set(h_arr)
        cp.cuda.Stream.null.synchronize()
        print(f"  PCIe Pinned H2D : {sz / ((time.perf_counter() - t0) / 10) / 1e9:7.2f} GB/s")
        d_arr.get(out=h_arr)
        cp.cuda.Stream.null.synchronize()
        t0 = time.perf_counter()
        for _ in range(10):
            d_arr.get(out=h_arr)
        cp.cuda.Stream.null.synchronize()
        print(f"  PCIe Pinned D2H : {sz / ((time.perf_counter() - t0) / 10) / 1e9:7.2f} GB/s")
        del d_arr
        cp.get_default_memory_pool().free_all_blocks()

        if vram_test:
            free_b, _ = cp.cuda.runtime.memGetInfo()
            test_bytes = int(max(0, free_b - int(reserve_gib * 1024**3)))
            test_bytes = (test_bytes // (256 * 1024 * 1024)) * (256 * 1024 * 1024)
            print(f"  VRAM Integrity  : Testing {test_bytes / 1024**3:.2f} GiB (2 patterns, pure device memory)...")
            if test_bytes < 256 * 1024 * 1024:
                print("  [SKIP] Not enough free VRAM after reserve.")
                return True
            n_u64 = test_bytes // 8
            buf = cp.empty(n_u64, dtype=cp.uint64)
            chunk = 8 * 1024 * 1024  # 64 MiB chunk (~200 MiB scratch overhead)
            for pat_id, seed in [(0, np.uint64(0xA5A55A5AF0F00F0F)), (1, np.uint64(0x5A5AA5A50F0FF0F0))]:
                t0 = time.perf_counter()
                for off in range(0, n_u64, chunk):
                    cnt = min(chunk, n_u64 - off)
                    idx_arr = cp.arange(off, off + cnt, dtype=cp.uint64)
                    buf[off : off + cnt] = (idx_arr * np.uint64(0x9E3779B97F4A7C15)) ^ seed
                cp.cuda.Stream.null.synchronize()
                mismatches = 0
                for off in range(0, n_u64, chunk):
                    cnt = min(chunk, n_u64 - off)
                    idx_arr = cp.arange(off, off + cnt, dtype=cp.uint64)
                    exp = (idx_arr * np.uint64(0x9E3779B97F4A7C15)) ^ seed
                    mismatches += int(cp.count_nonzero(buf[off : off + cnt] != exp).get())
                cp.cuda.Stream.null.synchronize()
                print(f"    Pattern {pat_id}     : {test_bytes / 1024**3:.2f} GiB in {time.perf_counter() - t0:.2f}s -> mismatches={mismatches}")
                if mismatches != 0:
                    del buf
                    cp.get_default_memory_pool().free_all_blocks()
                    print("  VRAM INTEGRITY  : FAIL")
                    return False
            del buf
            cp.get_default_memory_pool().free_all_blocks()
            print("  VRAM INTEGRITY  : PASS (0 mismatches)")
    return True


def main():
    ap = argparse.ArgumentParser(description="Verify all unlocked NVIDIA CMP 170HX GPUs on Windows.")
    ap.add_argument("--vram-test", action="store_true", help="Run 2-pattern full VRAM integrity test on every detected card")
    ap.add_argument("--reserve-gib", type=float, default=1.0, help="VRAM headroom to leave unallocated (default: 1.0 GiB)")
    args = ap.parse_args()

    gpus = discover_cmp_gpus()
    if not gpus:
        print("[ERROR] No CMP 170HX (10DE:20C2 / 10DE:2082) GPUs reported by nvidia-smi.")
        return 1

    print(f"Detected {len(gpus)} CMP 170HX GPU(s).")
    all_ok = True
    for gpu in gpus:
        if not verify_card(gpu, args.vram_test, args.reserve_gib):
            all_ok = False
    print("=" * 72)
    print(f"OVERALL RESULT: {'PASS' if all_ok else 'FAIL'}")
    return 0 if all_ok else 2


if __name__ == "__main__":
    sys.exit(main())
