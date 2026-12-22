# Ollama

`services.ollama-extra` configures [Ollama](https://ollama.com/) with shared performance and memory optimization defaults for workstations and laptops.

## Configuration

To enable Ollama on a host:

```nix
services.ollama-extra = {
  enable = true;
  # Optional: specify package variant (e.g. ollama-rocm or ollama-vulkan)
  package = pkgs.ollama-rocm;
};
```

## Shared Optimization Defaults

The module configures the following environment variables:

- `OLLAMA_FLASH_ATTENTION = "1"`: Enables Flash Attention for accelerated inference and reduced VRAM overhead.
- `OLLAMA_KV_CACHE_TYPE = "q8_0"`: Quantizes the Key-Value (KV) attention cache to 8-bit, cutting KV cache memory consumption in half without noticeable output degradation.
- `OLLAMA_CONTEXT_LENGTH = "8192"`: Sets a safe default context window size to prevent running out of VRAM/RAM on local desktop and laptop machines.
- `OLLAMA_NUM_PARALLEL = "1"`: Restricts concurrent inference slots to 1 to avoid multiplying KV cache memory consumption.
- `OLLAMA_MAX_QUEUE = "512"`: Configures queue depth for batch requests and embedding tasks.
- `OLLAMA_MAX_LOADED_MODELS = "1"`: Ensures at most one model runner is kept resident at a time, evicting the previous model when switching models or pulling an updated digest so multiple runners do not pile up in VRAM.
- `OLLAMA_KEEP_ALIVE = "7m"`: Keeps the active model resident for 7 minutes after the last request (slightly above Ollama's 5-minute default and down from the previous `24h` setting). This keeps back-to-back test suites (<5 min) warm without leaving idle ROCm/KFD contexts and gigabytes of VRAM pinned all day.

## Memory and Battery Considerations

Cold-start model load times measured on `titan` (AMD Radeon RX 7600 XT 16 GiB, `ollama-rocm`):

- `gemma4:e2b`: ~4.4–8.8 s (depending on whether the draft model and multimodal projector are loaded)
- `gemma4:12b`: ~5.3–8.4 s
- `gemma4:26b`: ~21 s

Setting `keepAlive = "7m"` (instead of `24h`) balances cold-start latency against memory and GPU health:

- **Previous `24h` assumption no longer holds on ROCm**: Keeping models resident for 24 hours assumes idle runners consume 0% GPU and ~2 GB of memory. That is true for small CPU/Vulkan workloads on laptops like `ixo`, but on `titan`'s RDNA 3 ROCm stack, idle `llama-server` runners can hold **~8.9 GiB** (for `gemma4:12b`) or **~2.8 GiB** (for `gemma4:e2b`) of dedicated VRAM and can trigger the `amdkfd`/MES 100%-busy idle bug (see below).
- **Test-suite warmth**: Short integration test runs (<5 min) still reuse the already-loaded runner without paying the 5–9 s reload penalty on every call.
- **Desktop responsiveness**: After 7 minutes of inactivity, Ollama unloads the model, frees VRAM for the GNOME compositor and browser, and tears down the KFD process and its hardware queues.
- **Per-host overrides**: Hosts with different trade-offs can override `services.ollama-extra.keepAlive` or `services.ollama-extra.maxLoadedModels` directly.

## AMD RDNA 3 (`titan`) ROCm Behavior & Tuning

`titan` runs `unstable-pkgs.ollama-rocm` on an **AMD Radeon RX 7600 XT (`gfx1102`, 16 GiB VRAM)** with:

```nix
services.ollama-extra = {
  enable = true;
  package = unstable-pkgs.ollama-rocm;
  environmentVariables = {
    # Work around RDNA 3 (gfx1102) ROCm/MES idle 100% gpu_busy_percent bug (ROCm/amdgpu#153)
    GPU_MAX_HW_QUEUES = "1";
  };
};
```

### Multi-Runner VRAM Pileup & `OLLAMA_MAX_LOADED_MODELS = "1"`

Without `OLLAMA_MAX_LOADED_MODELS = "1"`, Ollama may keep multiple runners resident concurrently when switching models or after `ollama pull` updates a model tag's digest. On `titan`, this previously left an old `gemma4:e2b` runner (`~2.8 GiB`), a `gemma4:12b` runner (`~8.9 GiB`), and a newly pulled `gemma4:e2b` runner loaded at the same time — pushing total VRAM to ~14.5 of 16 GiB (competing with GNOME) and forcing the third runner to fall back to CPU (`-ngl 0`).

### Known `ollama ps` VRAM Under-Reporting Bug

With newer Gemma 4 models on the `llama-server` backend (tracked upstream in `ollama/ollama#19996`), `ollama ps` and `/api/ps` can severely under-report VRAM usage (for example, showing `1.2 GB` for `gemma4:12b` when actual ROCm VRAM usage is `~8.86 GiB` / `9.52 GB` including draft model, KV cache, projector, and ROCm overhead, and `1.8 GB` for `gemma4:e2b` when actual usage is `~2.83 GiB`).

Do not rely solely on `ollama ps` when investigating VRAM pressure. Check actual KFD process allocations under `/sys/class/kfd/kfd/proc/*/vram_*`, `journalctl -u ollama`, or the **Temperatures & AMD GPU** Grafana dashboard (`/d/hardware`, see [monitoring.md](monitoring.md)).

### Known RDNA 3 ROCm/MES 100% Idle GPU Bug (`GPU_MAX_HW_QUEUES = "1"`)

On AMD RDNA 3 GPUs (`gfx1102`, RX 7600 XT), running ROCm/HIP applications that open multiple hardware queues can hit a known Microcode Engine Scheduler (MES) / `amdkfd` bug (tracked upstream in `ROCm/amdgpu#153`, follow-up to `ROCm/legacy-rocm-build#2625`):

- **Signature**: After inference finishes and `journalctl -u ollama` reports `all slots are idle`, `gpu_busy_percent` stays pinned at **100%**, clocks stay boosted (`sclk` ~2963 MHz, `mclk` ~1124 MHz), fans spin, and PPT power hovers around **~55 W** — while `mem_busy_percent` is near zero (~3%) and `vcn_busy_percent` is `0%`.
- **Root cause**: Each `llama-server` ROCm process opens multiple KFD hardware queues (default `GPU_MAX_HW_QUEUES=4` plus SDMA/service queues, visible as 6 entries under `/sys/class/kfd/kfd/proc/<pid>/queues/`). After HIP memory ops, the MES scheduler can fail to transition the queue back to idle until the process exits.
- **Workaround (`GPU_MAX_HW_QUEUES = "1"`)**: Limits HIP to a single physical hardware queue per process, multiplexing any extra streams onto it in round-robin fashion. For `llama-server` with `OLLAMA_NUM_PARALLEL = "1"`, token generation is inherently sequential on a single slot, so there is effectively no performance downside.
- **Immediate recovery**: If the GPU is already stuck at 100% busy while idle, restart Ollama to terminate the `llama-server` KFD processes:

  ```bash
  sudo systemctl restart ollama
  ```

  If `gpu_busy_percent` remains pinned at 100% even after `/sys/class/kfd/kfd/proc/` is empty, the `amdgpu` driver itself is wedged and a reboot is required.

### `ollama-rocm` vs. `ollama-vulkan` on RDNA 3

| Aspect                          | `ollama-rocm` (`/dev/kfd` + HIP)                                                                     | `ollama-vulkan` (Mesa RADV via `/dev/dri`)                                                   |
| ------------------------------- | ---------------------------------------------------------------------------------------------------- | -------------------------------------------------------------------------------------------- |
| **Token generation (decode)**   | `titan` `gemma4:12b` baseline: **~55–69 tok/s**                                                      | Very close (usually within ~5–10%, sometimes tied) since decode is VRAM-bandwidth bound      |
| **Prompt processing (prefill)** | `titan` `gemma4:12b` baseline: **~188–483 tok/s**; typically faster on long prompts                  | Slightly slower on long prompts, fine at `OLLAMA_CONTEXT_LENGTH = "8192"`                    |
| **VRAM / RAM efficiency**       | Higher per-process HIP/KFD overhead (~0.5–1 GiB); stricter contiguous allocations                    | Lower driver overhead; shares VRAM cleanly with GNOME/browser via Mesa RADV                  |
| **Idle GPU Busy % & power**     | Prone to RDNA 3 `amdkfd`/MES idle bugs (mitigated by `GPU_MAX_HW_QUEUES = "1"` + `keepAlive = "7m"`) | Clean idle clocks/power; no `amdkfd`/MES hardware queues                                     |
| **Feature maturity in Ollama**  | Best tested with new architectures (`gemma4`), Flash Attention, and quantized KV caches (`q8_0`)     | Occasionally lags upstream `llama.cpp` Vulkan fixes or hits RADV shader quirks on new models |

**Decision**: `titan` stays on **`ollama-rocm`** with `keepAlive = "7m"`, `OLLAMA_MAX_LOADED_MODELS = "1"`, and `GPU_MAX_HW_QUEUES = "1"` to keep peak Gemma 4 speed and feature compatibility. `ixo` uses **`ollama-vulkan`** (`OLLAMA_VULKAN = "1"`, `OLLAMA_IGPU_ENABLE = "1"`) for its Intel Arc iGPU. If `titan` ever continues to hit MES idle hangs despite `GPU_MAX_HW_QUEUES = "1"`, switching `titan` to `ollama-vulkan` is a straightforward fallback to benchmark against the `gemma4:12b` baseline above.

### Debugging Commands

Check real GPU engine activity, clocks, power, VRAM, and GTT spillover directly from sysfs:

```bash
for f in gpu_busy_percent mem_busy_percent vcn_busy_percent \
         mem_info_vram_used mem_info_vram_total mem_info_gtt_used; do
  echo "$f: $(cat /sys/class/drm/card1/device/$f)"
done
cat /sys/class/drm/card1/device/hwmon/hwmon*/power1_average
```

Inspect active ROCm/KFD processes, VRAM per process, and open hardware queues:

```bash
for d in /sys/class/kfd/kfd/proc/*; do
  [ -d "$d" ] || continue
  echo "PID $(basename "$d"): vram=$(cat "$d"/vram_* 2>/dev/null) queues=$(ls "$d"/queues 2>/dev/null | wc -l)"
done
```

Check recent Ollama runner loads, memory breakdowns, and idle timings:

```bash
journalctl -u ollama --since "1 hour ago" --no-pager \
  | grep -E "sched\.go|llama-server started|ROCm0|print_timing|all slots are idle"
```

These same engine busy %, KFD VRAM, GTT usage, and KFD process/queue metrics are collected every 15 s by `prometheus-amdgpu-extra` and plotted on the **Temperatures & AMD GPU** Grafana dashboard (`/d/hardware`); see [monitoring.md](monitoring.md).
