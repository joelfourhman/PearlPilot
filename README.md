# PearlPilot

**Lock Windows. Wait. Mine PearlHash.**

PearlPilot is a Windows tray app that builds and manages **Linux WildRig inside Docker**. It handles your payout address, mining policy, temperature protection, live statistics, updates and recovery. No Windows miner, private keys or manual Docker commands are required.

For rented NVIDIA GPUs, see the [standalone WildRig image for Clore.ai](Clore/README.md).

[Get started](#get-started) · [Everyday use](#everyday-use) · [GPU power](#mining-specific-gpu-power-limits) · [Power tuning](#tune-gpu-power) · [Updates](#updates-and-rollback) · [Security](#security-model) · [Troubleshooting](#troubleshooting) · [Development](#development)

## Get started

### Before you clone

You need:

- **Windows 11 x64**, Git and Windows PowerShell 5.1, which is included with Windows.
- An **NVIDIA GPU** and a current Windows NVIDIA driver with working `nvidia-smi`.
- **Docker Desktop**, running Linux containers with **Use the WSL 2 based engine** enabled. Start Docker Desktop before installing PearlPilot.
- At least **2 GiB free** on the Windows data drive and in Docker storage, plus Internet access to GitHub, Docker Hub, Ubuntu packages and your mining pool.
- A **public PRL payout address**. Never enter a private key or recovery phrase.

Docker GPU passthrough requires WSL2. If it is not already working, follow [Docker's Windows GPU guide](https://docs.docker.com/desktop/features/gpu/) and [NVIDIA's WSL guide](https://docs.nvidia.com/cuda/wsl-user-guide/index.html). Install drivers on Windows, not inside Docker Desktop's managed Linux distribution. AMD/Intel GPUs and a native Linux tray app are not supported.

### Clone, install, enter your address

Run these commands in a regular PowerShell window. The tray app will request administrator permission when it launches:

```powershell
git clone https://github.com/joelfourhman/PearlPilot.git
cd PearlPilot
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\Install.ps1
```

The installer checks prerequisites, verifies and downloads the latest official stable Linux WildRig release, builds the image, validates GPU/CUDA access, and opens first-run settings after Windows administrator approval. The first build can take several minutes.

1. Enter your public payout address. Confirm your worker name and GPU index; the defaults suit a single GPU.
2. Choose automatic mining and sign-in startup if wanted. Optionally enter a mining GPU power limit in watts; blank leaves power limiting off. Then **Save**.
3. Choose **Mine now** on **Overview** or in the tray menu, or let the automatic policy wait until Windows has been locked for three minutes.

Existing installations keep their wallet, worker, policy and other preferences. **Exit a running PearlPilot before using `Install.ps1`**; the installer refuses to compete with its worker. You can also update through the tray as described below.

## Everyday use

Double-click **`RunPearlPilot.vbs`** to start the app without a console window. If you enabled sign-in startup, PearlPilot starts automatically for your Windows account.

Every unelevated launch requests administrator permission through Windows UAC, including sign-in startup. Approve with the **same Windows account** to keep using your settings. Cancelling exits before the tray or mining worker starts. Already elevated launches continue directly. The existing startup task runs with limited privileges and goes through this prompt; it does not bypass approval with a highest-privilege task.

PearlPilot's windows use the pearl icon and their own taskbar identity, separate from ordinary PowerShell windows. Relaunch the app after upgrading to apply taskbar branding changes.

| Tray control | What it does |
| --- | --- |
| **Mine now / Stop mining** | Start a manual session, or stop and persist the stop choice |
| **View backend details / Retry mining controller** | Appears when the controller reports a problem. Retry preserves your mining preferences |
| **Automatic mining** | Enable or disable the lock/idle policy; re-enabling clears a saved manual stop |
| **Open Menu** | Open the dashboard and the combined Settings & Activity view |
| **Exit PearlPilot** | Stop the owned miner and exit the tray app |

The tray popup includes a mini-dashboard with hashrate, hottest selected GPU temperature, total selected GPU power and efficiency. Unavailable or stale readings display `—`; heat warnings highlight the temperature.

**Menu** opens on **Overview**. The two charts show hashrate and temperature alongside GPU activity, power, accepted shares and pool connection. Hover over a truncated warning to read it in full. Under **Settings & Activity**, opening **Preferences** or **Tools** pauses mining. You can open **Performance** and **Logs** while mining continues.

During recovery, Overview and the tray show a short reason and the next retry countdown. **Retry mining controller** can interrupt startup backoff or replace an exited worker. Open **Tools** for the full controller message. Cancelling first-run setup leaves sign-in startup unregistered. If a saved setting needs repair, PearlPilot opens Preferences before allowing mining.

Exiting waits for the mining controller to finish cleanup before releasing the tray session. A rapid relaunch can wait up to 30 seconds for the previous controller's backend lock; it does not start a second controller against the same resources.

### Live statistics and cooling insights

**Mining Overview** shows mining state, pool connection, shares, GPU utilization, and power. Status labels are stable: healthy idle components show **Ready** in green, an active miner shows **Mining**, and stale readings or faults show warnings. Readings older than 15 seconds are stale. GPU queries run in the background, normally every 10 seconds, so a slow query does not block the tray. Missing or stale GPU temperature data prevents mining.

Efficiency is current hashrate divided by the combined power draw of every selected GPU, displayed in **TH/s/W**. It appears in the tray mini-dashboard only while mining with fresh hashrate and valid positive power readings for every selected GPU. This measures GPU efficiency, not total system power or mining profitability.

The **Overview temperature chart** plots the last five minutes of the hottest selected GPU temperature, with the configured cutoff, the resume threshold while cooling, confirmed heat-stop/restart markers, and gaps for missing readings. Times are local. The compact chart footer identifies the temperature trend or active cooldown; GPU readiness is already shown above the dashboard. The chart batches redraws when samples change and advances its time window at the sampling cadence. History stays in memory for the current app run; changing the selected GPUs clears the chart.

Heat warnings appear within 5 °C of the configured cutoff and when thermal protection blocks mining. With the default 82 °C limit, mining can resume at 72 °C or below, subject to the other mining policies. PearlPilot never sends Windows notification balloons or toasts. Heat warnings remain in Overview and the tray, and are written to the log; available updates appear in Overview.

The **Performance** section shows heat-stop/restart counters only after a heat event in the current **PearlPilot run**, resetting when the app exits. Heat warnings appear when needed. Cooling statistics remain tracked internally.

- **Heat stops / restarts:** confirmed thermal stops and confirmed mining restarts after cooling. Repeated hot samples and failed starts do not increment these counters.

### Per-GPU readings and daily totals

Open **Settings & Activity → Performance** to see each selected GPU's model, temperature, load, draw and driver. Stale readings disappear. The table below shows the most recent 90 recorded local dates across all sessions and payout settings.

- Mining time and average TH/s use fresh, continuous samples from normal mining sessions. Pauses, tuning runs, restarts and gaps over 15 seconds do not add time.
- GPU kWh estimates energy by integrating the total power of the selected GPUs. Coverage is the percentage of recorded mining time with usable readings on every selected GPU. Other PC components are excluded.
- Accepted shares are counted when observed. Missing readings can leave gaps, so use the pool's records for reconciliation.

PearlPilot saves totals in `%LOCALAPPDATA%\PearlPilot\Runtime\daily-performance.json` about once per minute and on clean exit. The file contains no wallet, worker name, pool, GPU identifiers or raw samples. A sudden exit can lose the latest unsaved interval. If the file becomes unreadable, the current session continues in memory and the original file is preserved.

### Mining chart

The **Mining** chart shows actual hashrate in **TH/s** over the last five minutes. The **Temperature** chart uses a tighter adaptive scale that includes all visible temperatures and the configured cutoff. The cutoff is labeled directly; the resume threshold appears only while thermal protection is cooling the GPU. Both charts mark their latest fresh value and share the same five-minute time axis. Round, adaptive Y-axis ticks follow the visible readings. Hashrate has at least a 10% range to avoid exaggerating tiny fluctuations; genuine recent drops to zero remain visible. Old startup/idle readings age out of the view instead of stretching the scale for 15 minutes. Overview opens in a compact window; resizing or maximizing uses the available height for both plots instead of leaving a blank area beneath them. Missing readings, pauses and miner restarts produce gaps.

Accepted shares remain a session total above the mining chart, with a **five-minute average shares/min** readout underneath. The rate waits for five minutes of continuous valid readings, resets on pauses or miner restarts, and uses an interpolated boundary for irregular polling. It is an estimate between observations. Earnings, balance figures and pool-account polling are not included.

### Mining-specific GPU power limits

In **Settings & Activity → Preferences**, enter one **Mining GPU power limit (watts)**, such as `450`. Leave it blank to disable power limiting. This value applies to all selected mining GPUs and must fit each GPU's supported range and original limit. Existing settings and thermal cutoffs (including a saved 84 °C limit) are preserved.

PearlPilot reads the **current** limit immediately before each mining session, durably records it by GPU UUID in `Runtime/gpu-power-recovery.json`, applies the mining limits, and verifies readback before starting WildRig. For an RTX 5090 already set to 575W, choose 450W to mine at that cap and return to the captured 575W afterward. Neither value is a default for other hardware. Limits above the captured original are rejected.

All normal stop paths restore and verify the captured limits: activity/unlock, manual stop, heat protection, miner failure, worker exit, and Windows session ending. Benchmarks use the same capture/restore transaction. A killed worker or interrupted shutdown may prevent immediate restoration; the next worker startup stops any inherited miner and restores the journal before accepting mining or maintenance requests. Failed restorations remain in the journal and block new mining. Do not delete this file while recovery is pending. Uninstall also restores power before it can delete user data. While inactive, PearlPilot only retries an outstanding restoration; it never enforces a mining limit.

NVML is preferred, with `nvidia-smi` fallback. [NVIDIA documents](https://docs.nvidia.com/deploy/nvml-api/latest/api/group__nvmlDeviceCommands.html) that power-limit writes require administrator permission and hardware/driver support. PearlPilot uses the existing hidden worker and backend mutex. No Windows service is installed. If an enabled power change is unsupported, denied, or fails readback, mining stays stopped and the UI/log reports the error. Disabling the option permits ordinary mining after any outstanding restoration succeeds.

### Logs

**Export diagnostics** saves a local text report in the Logs folder and selects it in Explorer. It includes controller state, release versions, validation flags and prerequisite results. The report excludes raw messages, addresses, settings, device identifiers and file paths. Nothing is uploaded. To refresh the prerequisite results, run **Tools → Diagnostics** first.

Select **Settings & Activity → Logs** to display the most recent 150 lines from the selected PearlPilot or WildRig log. It refreshes every two seconds only while visible. Scrolling up pauses automatic following so new entries do not move the entry you are reading; returning to the bottom resumes following. **Refresh** reads immediately, and **Open log folder** opens the source files.

**Clear Logs** clears the selected log's display immediately. A saved timestamp cutoff keeps earlier entries hidden across polling, refreshes and app restarts, including when Docker rewrites recent log history. It does not delete source logs or affect mining. New entries appear normally. The cutoff lives in `Runtime\log-view.json`; unreadable view state is ignored so the menu remains usable, and the next successful clear saves fresh view state.

### Starting and stopping

Normal startup reevaluates automatic policy; it does not restore a manual mining session. A manual stop survives restarts. To explicitly start manually from a terminal:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\PearlPilot.ps1 -MineNow
```

### Mining policy and settings

| Setting | Default and behavior |
| --- | --- |
| Pool | `pool.pearlhash.xyz:9000`; accepts `host:port`, `stratum+tcp://host:port` or `stratum+ssl://host:port` |
| Worker | `pearlpilot`; 1–32 letters, numbers, dots, underscores or hyphens |
| GPU index | `0`; use comma-separated indices for multiple GPUs |
| Mining GPU power limit | Blank/off; one wattage cap for all selected GPUs, applied only while mining and restored afterward |
| Wait after lock | 3 minutes; adjustable from 0–60 |
| Stop temperature | 82 °C; mining resumes after cooling by 10 °C; adjustable from 50–95 °C |
| Unlocked idle minutes | `0` disables idle mining; 1–120 allows mining after that much inactivity |
| Pause for processes | Optional comma-separated game/GPU-app process names, with or without `.exe` |
| Auto-update WildRig when idle | Off by default. Installs new stable releases when mining is idle; update discovery is always automatic |
| PearlHash kernel / intensity | Kernel `2`, intensity automatic; blank uses WildRig's default; explicit intensity accepts 1–64 |

Unlocking or activity stops automatic lock/idle mining. Manual mode overrides ordinary activity, while **temperature, missing telemetry, configured game processes and suspend stop both modes**. Every selected GPU must report a temperature. PearlPilot does not change clocks, voltage or fan settings. GPU power limits change only when you set a mining limit or explicitly run power tuning.

`MINING` means the container is running, doing recent positive work and connected to the pool. `STARTING` alone is not success. Share counters are reported separately, and a new image stays on functional probation until an accepted share arrives. Unknown or unavailable statistics remain unavailable; the 60-second average needs sufficient uptime.

### Tune GPU power

The **Power comparison** chart shows each tested limit, measured draw, average TH/s, TH/s/W, and percentage of the fastest stable rate. It highlights the balanced choice and marks excluded measurements. The same 10 °C cooldown applies to tuning and ordinary mining, even when you switch pages.

**Settings & Activity → Tools → Tune power (~9m)** tests GPU wattage against actual PearlHash throughput. Confirm the prompt to run live mining at five automatically selected caps across the supported range, plus your saved mining cap if different (up to six points). Limits stay within every selected GPU's supported range and never exceed its captured original limit. Multi-GPU runs use the same cap per selected GPU and report aggregate hashrate/power.

Each point restarts WildRig, warms up for 30 seconds, then measures for 60 seconds (roughly 9 minutes for six points, plus Docker startup overhead). Results show the configured cap, measured GPU draw, average TH/s and TH/s/W. Unstable readings, missing power/hashrate, poor pool connectivity, miner errors, or high rejection rates exclude a point from recommendations. At least two stable points are required. This is a short comparison of tested caps, not a guarantee of long-term stability or a global optimum.

The **balanced** recommendation is the lowest tested cap reaching at least **95% of the best stable hashrate**. The report also identifies the fastest and most efficient points. **Apply balanced** saves that one mining wattage value for the next mining session; it does not start mining or change desktop wattage. Changed GPUs, image, kernel/intensity or thermal cutoff require a new tune. Results stay locally in `Backend/power-tuning.json`.

Use **Cancel tuning**, leave Tools, or close the window to cancel. A stale UI heartbeat, changed mining settings, game detection, unavailable GPU telemetry, thermal cutoff or miner exit also stops the run. Original wattages are restored after each point and on every exit path, with the same persistent recovery used for ordinary mining. Failed restoration blocks new mining and preserves its journal. Previous partial measurements remain visible after interruption, but cannot be applied as a recommendation. Diagnostics, Rollback and Retry controller remain alongside tuning. The older kernel comparison remains available through `Invoke-PPBenchmark`; it is not run automatically.

## Updates and rollback

PearlPilot checks official stable releases automatically at startup and every six hours, including while mining. Checks run in the background without interrupting miner supervision; failed checks retry after 15 minutes. **Update WildRig** appears on **Overview** only when a newer release is known and the controller is reachable. Clicking it opens Tools, pauses mining, and requests the update.

Automatic installation is separate from update discovery. It is off by default; enable **Auto-update WildRig when idle** under **Settings & Activity → Preferences** to opt in. Existing preferences are preserved. Automatic installation waits for fresh idle policy and never updates a mining session in place.

PearlPilot downloads the official stable Linux release, builds the Docker image, and runs compatibility checks before switching images. If the new image fails during mining, PearlPilot can restore the previous working image. You can also choose **Rollback** under **Settings & Activity → Tools**. To install a specific stable release from the command line, pass `-Version` to `Install.ps1`.

## Security model

The downloaded miner is treated as untrusted third-party native code:

- Only the official **Linux x86_64** archive is accepted. PearlPilot checks the published checksum when GitHub supplies one. Extraction rejects unsafe paths, links, devices, duplicates, oversized archives and unsupported layouts.
- **Image builds never execute WildRig or its bundled scripts.** Version/help validation happens afterward with no network, no GPU access, a non-root user, a read-only filesystem and the runtime limits. Timed-out helper containers are explicitly removed.
- Mining runs as **UID 65532**, with all Linux capabilities dropped, no-new-privileges and Docker's default seccomp filtering. Miner files are root-owned/read-only; scratch space is bounded, non-executable tmpfs. CPU, memory/swap, process, core-dump and log limits apply.
- No host directory, Docker socket or private credentials are mounted. The public payout address is passed at runtime, never baked into an image. The miner API is exposed only on an ephemeral **127.0.0.1** port.
- Runtime references use the verified **immutable image ID**, with ownership/version/hash/security-policy checks. Docker cannot automatically restart mining. Windows/native fallback is disabled.
- A serialized worker supervises parent identity, fresh policy, thermal safety and bounded recovery. Stop confirmation acknowledges the current intent. Benchmark requests expire and belong to one live setup panel. An operational 30-second lease stops ordinary unattended mining after controller loss.

**Docker reduces exposure; it does not guarantee containment.** GPU passthrough exposes the host driver. Mining needs outbound networking, and this project does not implement a pool-only egress firewall: malicious code could contact reachable Internet, LAN or host services. The lease shares the miner's container user and is not a boundary against hostile code. Kernel, driver or runtime vulnerabilities remain relevant; a separate mining machine provides a stronger boundary.

The Ubuntu LTS base, certificate bootstrap source and dated package snapshot are pinned. Rebuilding alone does **not** pick up new security fixes. Maintainers must deliberately update base digests/snapshot dates and retest. Keep Docker Desktop, WSL and the Windows NVIDIA driver updated through their supported mechanisms. PearlPilot does not replace or restart those host components.

References: [official WildRig releases](https://github.com/andru-kun/wildrig-multi/releases), [Docker runtime controls](https://docs.docker.com/engine/containers/run/), [Docker security](https://docs.docker.com/engine/security/), [Ubuntu security notices](https://ubuntu.com/security/notices).

## Troubleshooting

| Symptom | Next step |
| --- | --- |
| Docker unavailable / commands time out | Start Docker Desktop, select Linux containers and enable its WSL2 engine. If Docker is unresponsive, restart Docker Desktop, then choose **Retry mining controller** in the tray. Restarting Docker interrupts other containers. |
| GPU/CUDA check fails | Confirm host `nvidia-smi`, then run **Diagnostics**. Review the Windows NVIDIA driver and WSL GPU setup; `nvidia-smi` alone is not proof of CUDA initialization. |
| Download checksum mismatch | Retry **Update** to fetch the official download again. |
| Build fails | Open `%LOCALAPPDATA%\PearlPilot\Backend\last-build.log`. Check connectivity to Docker Hub, GitHub and the Ubuntu snapshot, plus Docker disk space. |
| STARTING persists | Inspect pool/DNS connectivity, payout address, API errors and miner logs. No useful work for 120 seconds triggers bounded recovery. |
| Repeated failures / ERROR | Correct the cause and choose **Retry**. Mining failures stop after six attempts. Docker connection outages keep retrying with a capped delay and preserve the mining failure count. A missing image or name conflict requires a fix. |
| Controller offline / Mine now disabled | Choose **Retry mining controller** in the tray. The new worker waits for any earlier cleanup. If it exits again, check `Logs\PearlPilot.log` for startup or lock errors. |
| Cooling down / telemetry unavailable | Allow a 10 °C cooldown and verify temperatures for every configured GPU. Check GPU readiness, heat warnings and the temperature chart. Missing or stale GPU temperatures block mining; application log transitions include policy, GPU temperature and telemetry availability. |
| UAC cancelled / tray never appears | Launch `RunPearlPilot.vbs` again and approve administrator permission for the same Windows account. Cancelling leaves the app and worker stopped. |
| Power limit unsupported or denied | Check the NVIDIA host driver and the supported wattage range. PearlPilot refuses to mine with an enabled cap it cannot apply and verify; clear the wattage field to opt out after any pending restoration succeeds. |
| Original power restoration failed | Keep `Runtime/gpu-power-recovery.json`. Fix the driver/permission error and retry or relaunch PearlPilot; recovery retries the saved original limits before new mining. |
| Tuning has no balanced recommendation | At least two stable points are required. Review temperature, pool connectivity and excluded measurements, then rerun. Partial or interrupted runs cannot be applied. |
| Five-minute share average shows `—` or warming up | Allow five minutes of continuous fresh mining readings. Pauses, stale telemetry and miner restarts reset that window. |
| Tray efficiency shows `—` | Mining must be active with fresh hashrate and valid positive power data for every selected GPU. Paused mining, unavailable power data and stale readings do not produce an efficiency estimate. |
| Saved settings cannot be read | Back up and repair `%LOCALAPPDATA%\PearlPilot\config.json`, or move it aside to configure again. Invalid JSON is not silently overwritten. |
| Exit code 139 during shutdown | This occurred with upstream 0.51.8 in testing. Cleanup is checked separately; an intentional stop does not trigger restart. |

Settings and runtime data live in **`%LOCALAPPDATA%\PearlPilot`**, outside your checkout. `config.json` holds preferences; `Logs` holds application/miner logs; `Backend` holds downloads, image records, diagnostics and benchmark results; `Runtime` holds worker IPC, recovery state and log-view cutoffs. Temperature history and per-run thermal statistics are not persisted. Unknown saved settings survive upgrades. Cleanup is limited to PearlPilot ownership labels and never globally prunes Docker resources.

## Development

There is no compiled Windows app, package manager, Python requirement or separately installed PowerShell module. The checkout contains everything except the host prerequisites and verified downloads.

```powershell
# Same syntax, unit, Windows Forms UI and worker-IPC checks as CI:
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\Tests\Run-Tests.ps1

# Shell syntax and synthetic Clore configuration checks using Bash:
bash Tests/Test-Clore.sh

# Build and validate without opening Settings or starting mining:
# Exit PearlPilot first when using the default per-user data directory.
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\Install.ps1 -NoLaunch

# Deliberate 60-second mining acceptance test; exit PearlPilot first:
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\Tests\Test-DockerBackend.ps1 -AuthorizeMining -Seconds 60
```

For a completely separate, empty installation cache, use `Install.ps1 -NoLaunch -DataRoot <absolute-directory>`. This builds/validates without touching your regular installation or requiring a configured wallet. Custom data roots are build/validation targets; the tray uses its standard per-user directory.

The mining smoke test requires positive work, GPU activity, a connected pool, an accepted share and confirmed cleanup. A short session may find no share and correctly remain unvalidated. Tests do not establish long-term stability or physical lock/sleep/sign-in behavior.

Power and tuning tests simulate driver writes and Docker operations, including multi-GPU restoration, forced process termination, permission failures, thermal cutoff, cancellation, warmup exclusion, stability checks, balanced recommendations and applying results. UAC launch and cancellation paths are mocked; CI does not approve Windows prompts or run a live power sweep.

The regular suite also covers scrollbar overflow and resizing, duration formatting, log clearing and scroll position, background GPU polling, stale readings, efficiency, chart rendering and thermal statistics using simulated samples. It does not start mining or deliberately heat the GPU. Test output and UI previews stay under the ignored `Tests/.test-output/` directory. Charts use the Windows .NET Framework chart control; no external chart package is required.

| Path | Purpose |
| --- | --- |
| `Install.ps1`, `RunPearlPilot.vbs`, `Uninstall.ps1` | Install/update, hidden launch and removal |
| `PearlPilot.ps1`, `Core/TrayActions.ps1` | Windows events, tray actions, policy and worker coordination |
| `Core/PearlPilot.psm1`, `Core/Windows.ps1` | Configuration, application module entry point and Windows integration |
| `Core/MiningPolicy.ps1`, `Core/GpuTelemetry.ps1` | Session and thermal rules, background GPU polling |
| `Core/History.ps1`, `Core/Performance.ps1`, `Core/Diagnostics.ps1` | In-memory charts, daily aggregates and local support reports |
| `Core/Power.ps1`, `Core/NvmlPower.cs` | NVML/SMI power access, durable restoration, power sweep and recommendation helpers |
| `Core/Backend.psm1`, `Core/BackendWorker.ps1`, `Core/Controller.ps1` | Atomic messages, authorization, worker loop and recovery |
| `Core/DockerRuntime.ps1`, `Core/Installation.ps1` | Container lifecycle, validation, release discovery, upgrades and rollback |
| `Core/MinerTelemetry.ps1`, `Core/Benchmark.ps1` | WildRig metrics and authorized benchmarks |
| `Core/Menu.ps1`, `Core/TrayMenu.ps1`, `Core/Overview.ps1` | Windows Forms navigation, tray and dashboard |
| `Core/*Page.ps1`, `Core/Dashboard.ps1`, `Core/TuningChart.ps1` | Activity views and chart rendering |
| `Core/Docker/` | Pinned miner image, CUDA probe and container lease supervisor |
| `Assets/` | Windows tray and desktop shortcut icon |
| `Tests/` | Regression fixtures, project checks and opt-in hardware smoke test |

The installer stages the verified distribution for `Core/Docker/Dockerfile`. The CUDA probe compiles with warnings treated as errors. Production images omit the compiler and NVIDIA kernel drivers.

## Uninstall

```powershell
# Remove startup and owned runtime resources; keep preferences and logs:
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\Uninstall.ps1

# Also delete per-user settings, logs and cached downloads:
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\Uninstall.ps1 -DeleteUserData
```

Use `-WhatIf` to preview either command. The uninstaller requests a clean shutdown from this checkout's tray and waits for the tray and worker locks. If setup is open or the tray cannot respond, exit PearlPilot and retry. Uninstall preserves unrelated processes, Docker resources and the checkout itself.

## License

PearlPilot is available under the [MIT License](LICENSE). The installer downloads WildRig separately from its upstream release.
