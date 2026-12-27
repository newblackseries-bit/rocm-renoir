# ROCm on Renoir (gfx90c)

An unofficial installer that makes ROCm work on AMD Renoir APUs (Ryzen 4000G
series, iGPU target `gfx90c`) - hardware AMD does not support in ROCm at all.

## The problem

The integrated GPU in Renoir APUs reports itself as `gfx90c`. That target
appears nowhere in ROCm:

- It is absent from the ROCm support matrix of every release, current ones
  included. AMD states that hardware not in the matrix is unsupported and
  prebuilt libraries error out on it.
- TheRock nightly builds ship no `gfx90c` family. The ROCm wheel index
  returns 404 for `gfx90c`.
- Ollama, for example, silently drops the device at startup with
  "no rocblas support for gfx target gfx90c", because its supported set is
  derived from the rocBLAS Tensile files that ship for each target - and
  there is no Tensile file for gfx90c.

So the chip is capable, but every layer of the stack refuses it by name.

## How this installer fixes it

Three parts, all pinned and hash-verified:

1. **ROCm 7.2.4 userspace from the official AMD apt repo**, unpacked with
   `dpkg -x` into `/opt/rocm-7.2.4` (no apt install, so the layout is exactly
   the verified one and nothing depends on dkms). Every `.deb` is checked
   against the SHA-256 in the repo's own Packages index before use. The
   index itself is fetched over HTTPS; unlike a full apt install, its
   Release file signature is not verified, so the hash chain rests on the
   TLS connection to AMD's repo. The important piece is ROCr 1.18 - see
   "Why not a newer ROCm" below.
2. **Identity override**: `HSA_OVERRIDE_GFX_VERSION=9.0.0` makes the runtime
   treat the chip as `gfx900` (Vega 10). gfx900 is the closest ISA that has
   no instructions gfx90c lacks. The override happens inside the HSA
   runtime, before library selection and code-object compatibility checks,
   and there is no second check against the real silicon.
3. **A merged rocBLAS Tensile library**: the stock 7.2.4 library files
   (1,793) flattened into one directory, overlaid with the 182 gfx900 files
   taken from a pinned TheRock nightly tarball (also SHA-256 verified),
   giving 1,975 files in `/opt/rocm-gfx900/tensile-merged`, selected via
   `ROCBLAS_TENSILE_LIBPATH`. This is what unblocks real GEMM work.

An environment file is written to `/etc/profile.d/rocm-gfx900.sh`. To
uninstall, delete that file, the two `/opt` prefixes, and the `cache/`
folder inside the repo (it holds the downloaded packages, about 6 GB).

## Requirements

- Ubuntu 24.04 (the only OS this recipe is verified on)
- A Renoir APU whose iGPU reports as gfx90c (Ryzen 4000G series; verified
  on a Ryzen 5 PRO 4650G)
- Access to `/dev/kfd` and `/dev/dri` (see the LXC notes if you run in a
  container)
- About 15 GB of free disk space; total downloads are about 6 GB
- Root: the installer writes to `/opt` and `/etc/profile.d`, installs five
  system packages with apt (`curl`, `ca-certificates`, `libdrm2`,
  `libdrm-amdgpu1`, `g++`), and keeps its download cache in a `cache/`
  folder inside the repo, so clone the repo somewhere writable

## Usage

```sh
# 1. Install the stack (safe to re-run)
sudo ./install.sh

# 2. Verify - install.sh already runs this at the end
#    (skip with ./install.sh --skip-verify)
./tests/run-tests.sh

# 3. Optional: build llama.cpp with HIP support for gfx900
./build-llama.sh
```

If the scripts lose their executable bit (for example after unpacking a
release archive), invoke them through bash instead: `bash install.sh`,
`bash tests/run-tests.sh`, `bash build-llama.sh`.

On a re-run, `install.sh` reuses downloads whose hash still matches. It skips
a finished step only if every file that step installed is still there with
the same size, and otherwise does the step again. If a download fails, it
names the file and says whether to re-run or to stop.

The test suite checks three levels: rocminfo reports the agent as
`gfx900:xnack+`, a HIP vector-add of 1M floats returns maxerr 0, and a
rocBLAS sgemm at 256x256x256 returns maxerr 0. The comparison is exact: any
nonzero error, however small, or a NaN fails the test.

CI has no GPU, so it does not run that suite on real hardware. It runs
shellcheck, checks the executable bits, tests the pass/fail logic with
simulated results (`ci/test-suite-logic.sh`), tests the re-run and download
error handling with small stand-in files (`ci/test-install-logic.sh`), and checks that every pinned
download still exists at its expected size (`ci/check-links.sh`, also weekly).

## Pinned versions

ROCm packages, all from `https://repo.radeon.com/rocm/apt/7.2.4` (noble):

| Package | Version |
|---|---|
| rocblas | 5.2.0.70204-93~24.04 |
| hsa-rocr | 1.18.0.70204-93~24.04 |
| hip-runtime-amd | 7.2.53211.70204-93~24.04 |
| rocminfo | 1.0.0.70204-93~24.04 |
| hipcc | 1.1.1.70204-93~24.04 |
| hip-dev | 7.2.53211.70204-93~24.04 |
| rocblas-dev | 5.2.0.70204-93~24.04 |
| rocm-llvm | 22.0.0.26084.70204-93~24.04 |
| rocm-device-libs | 1.0.0.70204-93~24.04 |
| rocprofiler-register | 0.6.0.70204-93~24.04 |
| comgr | 3.0.0.70204-93~24.04 |
| roctracer | 4.1.70204.70204-93~24.04 |
| hipblas | 3.2.0.70204-93~24.04 |
| hipblas-dev | 3.2.0.70204-93~24.04 |
| hipblas-common-dev | 1.4.0.70204-93~24.04 |
| hsa-rocr-dev | 1.18.0.70204-93~24.04 |
| rocsolver | 3.32.0.70204-93~24.04 |
| hipblaslt | 1.2.2.70204-93~24.04 (only `libhipblaslt.so*` and `librocroller.so*` are used) |

Other pinned inputs:

| Input | Pin |
|---|---|
| TheRock nightly (gfx900 Tensile files only) | 7.14.0a20260612, SHA-256 `dfba7aa05056ca4a022355901c5915777307035b637c551bc17bce11b0d8c03b` |
| llama.cpp (optional build) | v0.8.0, commit `8642541b255bfb5dc39cd351a178be09013a55d6` |

## Verified results

Measured on a Ryzen 5 PRO 4650G (Renoir, gfx90c), Ubuntu 24.04:

- `rocminfo` lists the GPU agent as `gfx900:xnack+`
- HIP vector add, 1M floats: **maxerr = 0**
- rocBLAS sgemm, 256x256x256: **maxerr = 0**
- llama.cpp v0.8.0 built with `-DGGML_HIP=ON -DAMDGPU_TARGETS=gfx900`,
  running the bge-m3 embedding model: per-sentence cosine similarity
  **0.99992 or higher** against the same model on the Vulkan backend, all
  25 layers offloaded to the GPU
- Latency at parity with Vulkan: 0.184 s vs 0.189 s median for a warm
  batch of 4 sentences

### Not tested yet

- **A from-scratch run of `install.sh` on real hardware.** The results above
  do not cover it: the complete run, from empty `/opt` and `cache/` folders
  to a passing test suite, has not been done.
- **Repairing a damaged install on real hardware.** Re-running after files go
  missing, and the download error messages, are only tested in CI with small
  stand-in files.

## Why gfx900, and why not a newer ROCm

- **gfx900 is the only safe override target.** gfx908 and gfx90a kernels
  use MFMA instructions that gfx90c does not have, and gfx906 kernels use
  dot-product instructions it also lacks. gfx900 has no such instructions,
  so its kernels are valid on this silicon.
- **Newer is broken here.** The ROCr 1.21 runtime from TheRock nightlies
  segfaults during initialization on this machine in every configuration
  tested. ROCr 1.18 from the ROCm 7.2.4 apt packages is the one that works,
  which is why the whole recipe is pinned to 7.2.4.

## Limitations

- Unofficial. Not supported by AMD in any way.
- The override makes the runtime believe the chip is a gfx900. Programs
  built for gfx908 or gfx90a will load and then fail or crash - they use
  instructions this chip does not have. Build everything for gfx900.
- The recipe is frozen at ROCm 7.2.4 for the reason above. It will not
  track newer ROCm releases unless a future ROCr works on this hardware.
- Expect embedded-GPU performance limits: the iGPU shares DDR4 bandwidth
  with the CPU, which is the real bottleneck for LLM workloads on Renoir.

## Running inside LXC

The container needs the GPU devices passed through from the host:

- Bind-mount `/dev/kfd` and `/dev/dri` into the container.
- Allow the cgroup device majors: `226` (dri) and `236` (kfd), for example
  `lxc.cgroup2.devices.allow: c 226:* rwm` and
  `lxc.cgroup2.devices.allow: c 236:* rwm` (Proxmox: the equivalent
  `lxc.cgroup2.devices.allow` lines in the container config).

`install.sh` stops with a clear error if `/dev/kfd` is missing.

## License

The code in this repository is MIT licensed - see [LICENSE](LICENSE).
ROCm and TheRock components are downloaded from AMD at install time and
remain under AMD's own licenses; they are not distributed in this repo.
