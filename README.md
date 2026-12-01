# BeefEmu

BeefEmu is a multi-console emulator frontend and collection of emulator cores written in [Beef](https://www.beeflang.org/). Its emulator cores include translations and adaptations of portions of ares. The frontend uses SDL3 for windowing, audio, and graphics; N64 also includes a ParaLLEl-RDP-derived CPU renderer and an optional Vulkan-accelerated path.

Portions derived from ares are copyright (c) 2004-2025 ares team, Near et al., and are licensed under the ISC license. See [`LICENSE-ares.txt`](LICENSE-ares.txt). BeefEmu is not an official ares release and is not affiliated with or endorsed by the ares authors.

The project is intended for learning, porting, and accuracy research. Individual console cores are at different stages of completion, and not every game is guaranteed to run correctly.

## Supported Systems

| System | Source directory | Accepted input | Description |
| --- | --- | --- | --- |
| Famicom / NES | `src/FC` | `.nes` | 6502, PPU, APU, and common mappers |
| Super Famicom / SNES | `src/SFC` | `.sfc`, `.smc`, `.swc`, `.fig` | 65816, SPC700, DSP, and dot-by-dot PPU |
| Game Boy / Game Boy Color | `src/GB` | `.gb`, `.gbc` | SM83, PPU, APU, mappers, and EEPROM |
| Game Boy Advance | `src/GBA` | `.gba` | ARM7TDMI, PPU, and APU; requires a BIOS |
| Nintendo 64 | `src/N64` | `.z64`, `.n64`, `.v64` | CPU interpreter, RSP, and RDP; HLE boot does not require an IPL/PIF ROM |
| PlayStation | `src/PS1` | `.cue` | CPU, GPU, GTE, MDEC, SPU, and disc images; requires a BIOS |

Commercial game ROMs, disc images, and BIOS files are not included. Only use files you are authorized to use.

## Requirements

The current project configuration defines Debug and Release builds for Windows x64 only:

- Windows x64.
- Beef toolchain, including `BeefBuild.exe`; the current development environment uses BeefBuild 0.43.6.
- The sibling [`libsdl-beef`](../libsdl-beef) project, which provides the Beef bindings for SDL3 and SDL_ttf.
- Native `.lib` and `.dll` files matching the binding versions under `libsdl-beef/dist/windows/x64`.
- Optional: a Vulkan 1.1 runtime and compatible GPU for N64 GPU RDP, GPU VI, and xBR scaling.

`BeefProj.toml` automatically links `SDL3.lib` and `SDL3_ttf.lib`, then copies `SDL3.dll` and `SDL3_ttf.dll` to `dist` after a successful build.

## Building

### Using the Beef IDE

Open `BeefEmu/BeefSpace.toml`, select either `Debug` or `Release` and the `Win64` platform, then build the `BeefEmu` startup project.

### Using BeefBuild

Run the following in PowerShell:

```powershell
& 'C:\Program Files\BeefLang\bin\BeefBuild.exe' `
  -config=Debug `
  -platform=Win64 `
  -workspace='<path-to>\BeefEmu'
```

Release build:

```powershell
& 'C:\Program Files\BeefLang\bin\BeefBuild.exe' `
  -config=Release `
  -platform=Win64 `
  -workspace='<path-to>\BeefEmu'
```

Output files:

| Configuration | Executable |
| --- | --- |
| Debug | `dist/BeefEmu_d.exe` |
| Release | `dist/BeefEmu.exe` |

### Debug Build Memory-Leak Check

The Debug build (`BeefEmu_d.exe`) checks for leaked objects when the process exits and shows a "Fatal Error!" dialog listing them. A clean exit shows no dialog. When you change code, keep these rules in mind:

- Every `static` field that is assigned with `new` needs `~ delete _` (or an explicit delete); static fields are not treated as references by the leak check.
- The GBA, SNES, N64 and PlayStation cores run their emulated components as Win32 fibers (`src/Scheduler.bf`). Code that runs on a fiber must not allocate heap memory, so everything it touches is created up front on the main thread.
- `Scheduler.Enter` registers the main thread's stack with the leak checker while it is switched into a fiber (`HostStackRoot`); without that, objects referenced only from `Main` would be reported as leaks.

The Release build does no leak check.

## Quick Start

After building, launch the emulator directly:

```powershell
.\dist\BeefEmu_d.exe
```

If no ROM is supplied, a file picker appears. You can also pass a ROM or disc descriptor at startup:

```powershell
.\dist\BeefEmu_d.exe 'D:\Roms\game.nes'
.\dist\BeefEmu_d.exe 'D:\Roms\game.gba' --bios 'D:\Bios\bios.bin' --scale 4
.\dist\BeefEmu_d.exe 'D:\Roms\game.z64'
.\dist\BeefEmu_d.exe 'D:\Roms\game.cue' --bios 'D:\Bios\scph5501.bin'
```

Press `F1` at runtime for the current system's control help, or `Ctrl+O` to switch games.

### BIOS Placement

**GBA**

The BIOS must be exactly 16384 bytes. The recommended location is `bios/bios.bin` next to the executable:

```text
dist/
├── BeefEmu.exe
├── SDL3.dll
├── SDL3_ttf.dll
└── bios/
    └── bios.bin
```

You can also specify it with `--bios <file>`. The included `testfiles/gba-bios/bios.bin` is an open-source replacement BIOS intended for testing, not high accuracy.

**PlayStation**

Based on the disc region, the emulator looks for BIOS names such as `scph5500.bin`, `scph5501.bin`, and `scph5502.bin` (older models of the same region are tried too). The search order is: the folder of the `.cue` file, its parent folder, the executable's folder, and finally `bios/` next to the executable. Using `--bios <file>` is the most explicit option. The BIOS region (Japan / America / Europe) is detected from the file name, so keep the `scphNNNN` part; `SCPH-5502.bin` and `scph_5502.bin` are accepted as well.

The disc data files referenced by the `.cue` must remain at their expected paths. The PlayStation frontend currently accepts `.cue` files only, not `.iso` or `.bin` files directly.

## Controls

### General Controls

| Key | Action |
| --- | --- |
| Arrow keys | D-pad or analog stick, depending on the system |
| `Z` / `X` | Usually B / A |
| `A` / `S` | L / R; L1 / R1 on PlayStation |
| `Enter` | Start |
| `Backspace` / `Right Shift` | Select; Z trigger on N64 |
| `Ctrl+O` | Open a ROM or disc |
| `F1` | Show / hide help |
| `F2` | Toggle default-scale window / native picture size |
| `F3` | N64: switch GPU / CPU RDP renderer |
| `F4` | Cycle scaling filters |
| `F5` | Reset the current game |
| `F6` | Toggle integer scaling |
| `F7` | N64: GPU renderer internal resolution 1x / 2x / 4x |
| `F9` | N64: switch GPU / CPU VI filters |
| `Tab` (hold) | Fast-forward: run without the speed limit; sound is muted while held |
| `Esc` | Quit |

### Speed Limit and Fast-Forward

In windowed mode emulation is locked to the console's real speed (about 60 fps for NES, SNES, N64 and NTSC PlayStation, 50 fps for PAL): it is paced by the audio queue, or by a timer when there is no audio device. The title bar therefore never shows much more than the console's native frame rate; `--test` runs headless and unthrottled and shows the real emulation speed.

Hold `Tab` to remove the limit. The picture is then refreshed less often (about 60 times per second on a fast machine, less when drawing is slow) so more time goes to emulation, the audio produced in the meantime is discarded, and the title bar shows `(fast-forward)`. Releasing `Tab` returns to normal speed immediately.

### System-Specific Controls

| System | Additional controls |
| --- | --- |
| SNES | `D` / `C` are X / Y |
| Game Boy Color | `I` / `J` / `K` / `L` tilt up / left / down / right; the arrow keys also control tilt |
| Nintendo 64 | Arrow keys move the analog stick; hold `Left Shift` for fine movement. `X` / `Z` are A / B, `I` / `J` / `K` / `L` are the C buttons, and `T` / `F` / `G` / `H` are the separate D-pad |
| PlayStation | `Z` / `X` are Cross / Circle, `C` / `D` are Square / Triangle, and `Q` / `W` are L2 / R2 |

### Scaling Filters

`F4` cycles through:

1. nearest
2. bilinear
3. sharp bilinear
4. pixel-art Scale2x
5. bicubic
6. CRT scanlines
7. LCD grid
8. xBR

xBR is the default. If Vulkan or `dist/shaders/xbr.spv` is unavailable, the emulator automatically falls back to CPU Scale2x. Enabling integer scaling with `F6` preserves the aspect ratio with black borders instead of stretching pixels by a non-integer factor.

## Save Files

In windowed mode, saves are written when switching games or exiting normally. Files are usually stored next to the original ROM or `.cue` file.

| System | Save files |
| --- | --- |
| NES | `.sav` |
| SNES | `.sav` |
| GB / GBC | `.sav`, `.rtc` |
| GBA | `.sav`, `.rtc` |
| N64 | `.eep`, `.sra`, `.fla` |
| PlayStation | `.mcd` |

Headless `--test` runs for NES, SNES, GB/GBC, GBA, and N64 do not write battery saves. N64 headless tests load and save cartridge data only when `N64_SAVE` is set.

PlayStation memory cards are raw 128 KiB images named after the `.cue` (`game.mcd`), so each disc of a multi-disc game has its own card. If an existing `.mcd` has a different size (for example a DexDrive `.gme` with a header or a truncated file), the emulator prints a message, uses a blank card for that session and never writes over the file. Reopening the same disc with `Ctrl+O` saves the running game's card first, so its saves are kept.

## Command-Line Options

Show the built-in help:

```powershell
.\dist\BeefEmu.exe --help
```

### General Options

| Option | Description |
| --- | --- |
| `--scale <n>` | Set the window scale |
| `--bios <file>` | Select a GBA or PlayStation BIOS |
| `--test <frames>` | Run headless for the specified number of frames |
| `--shot <png>` | Save the final frame when used with `--test` |
| `--help`, `-h` | Show help |

### NES Options

| Option | Description |
| --- | --- |
| `--pal` | Force PAL timing |
| `--prgram` | Provide 8 KB of PRG-RAM when the ROM header declares none |
| `--autostart` | Periodically press Start during tests |
| `--wav <file>` | Write 48 kHz mono WAV audio |
| `--text` | Print nametables as text for blargg on-screen results |
| `--match <png>` | Find the emulated frame closest to an ares screenshot |
| `--nestest <log>` | Run nestest from `$C000` and compare every instruction with a log |

NES test ROMs that support the blargg `$6000` result protocol return:

- `0`: passed.
- `2`: failed.
- `3`: no result within the requested frame count; inspect the screenshot or log for details.

### GB / GBC Options

| Option | Description |
| --- | --- |
| `--press <button>:<from>[-<to>]` | Hold a button during a frame range; repeatable |
| `--shot-at <frame>:<png>` | Save a specific frame; repeatable |
| `--gbselftest` | Run built-in SM83, mapper, EEPROM, and DMG rendering checks |

Supported button names are `up`, `down`, `left`, `right`, `a`, `b`, `start`, `select`, `cup`, `cdown`, `cleft`, and `cright`.

### GBA Debugging Options

Supported options include `--regs`, `--prof`, `--sample`, `--no-batch`, `--trace-io`, `--trace-timer`, and `--trace-flash`, plus:

```text
--trace-from <frame> <count>
--trace-pc <hex>
--trace-r1 <lo_hex> <hi_hex>
--count-pc <hex>
```

jsmolka/gba-tests reports the failed test number in `r12`; `r12 = 0` means the test passed.

### Built-In Self-Tests

```powershell
# Game Boy core self-test
.\dist\BeefEmu.exe --gbselftest

# Vulkan compute-wrapper self-test
.\dist\BeefEmu.exe --vktest

# PlayStation BIOS / disc headless test
$env:PS1_DISC = 'D:\Roms\game.cue'
.\dist\BeefEmu.exe --ps1test --bios 'D:\Bios\scph5501.bin' --test 60
```

Without `--bios`, `--ps1test` searches for a BIOS the same way windowed mode does (see [BIOS Placement](#bios-placement)), using the disc named by `PS1_DISC` to pick the region; with no disc it prefers the American BIOS (SCPH-5501 / 1001). The BIOS actually used is printed as `bios: <path>`.

PlayStation headless tests also support `PS1_TAP`, `PS1_SHOT`, `PS1_SHOTEVERY`, and `PS1_SHOTDIR`.

## N64 GPU Rendering

Windowed mode attempts to enable GPU RDP by default. If Vulkan, device capabilities, or shaders are unavailable, it automatically falls back to CPU RDP. The window title shows the active renderer.

Common environment variables:

| Environment variable | Description |
| --- | --- |
| `N64_GPU=0` | Force CPU RDP |
| `N64_GPU=1` | Force an attempt to use GPU RDP |
| `N64_GPU=2` | Keep CPU output authoritative while rendering with the GPU and reporting differences |
| `N64_UPSCALE=1\|2\|4` | Set the GPU internal rendering resolution |
| `N64_VI_GPU=0` | Force CPU VI filters |
| `N64_GPU_TRACE=1` | Log GPU driver-call progress to help locate crashes |
| `N64_TAP=f1,f2,...` | Press Start + A at the specified frames |
| `N64_SHOT=f1,f2,...` | Save VI output and the RDP color image at the specified frames |
| `N64_SHOTDIR=<dir>` | Set the N64 screenshot directory |
| `N64_RDP_TRACE=f1,f2,...` | Enable RDP renderer tracing at the specified frames |
| `N64_RDP_TEST=1` | Run RDP unit tests |
| `N64_RSP_TEST=1` | Run RSP interpreter tests |

`N64_RDP_TEST` and `N64_RSP_TEST` are triggered through the N64 ROM `--test` path, for example:

```powershell
$env:N64_RDP_TEST = '1'
.\dist\BeefEmu.exe 'D:\Roms\game.z64' --test 1
```

### GPU Resource Files

GPU RDP requires `dist/shaders/parallel-rdp.spv`. GPU VI requires `shaders/vi.spv`, and xBR requires `shaders/xbr.spv`. If the latter two are missing, the emulator falls back to CPU VI and CPU Scale2x respectively.

Extract the shader bank from ParaLLEl-RDP's `slangmosh.hpp`:

```powershell
node tools/make_spv_bank.js <parallel-rdp>\shaders\slangmosh.hpp dist/shaders/parallel-rdp.spv
```

Compile the project's compute shaders with `glslang`:

```powershell
glslang -V --target-env vulkan1.1 tools/vi.comp -o dist/shaders/vi.spv
glslang -V --target-env vulkan1.1 tools/xbr.comp -o dist/shaders/xbr.spv
```

The GPU path is still under development and may behave differently across GPUs and drivers. See [`VK_PORT.md`](VK_PORT.md) for design details and known limitations, and [`N64_PORT.md`](N64_PORT.md) for the N64 porting notes.

## Headless Test Examples

### NES

```powershell
.\dist\BeefEmu.exe .\testfiles\testroms\instr_test-v5\rom_singles\01-basics.nes `
  --test 3000 --prgram --shot .\basics.png
```

Run NES test ROMs in batches:

```bash
bash tools/run_tests.sh testfiles/testroms test-results 3000
```

The script requires Bash, `cygpath`, `timeout`, and `xargs`. It runs tests in parallel, stores per-ROM logs and screenshots in the output directory, and generates `summary.txt`.

### SNES

```powershell
$env:SFC_PRESS = 'start:300-310,a:500'
$env:SFC_SHOT = '600:frame600.png,900:frame900.png'
.\dist\BeefEmu.exe 'D:\Roms\game.sfc' --test 900
```

Set `SFC_PROF=1` to print scheduler performance statistics.

### GBA

```powershell
.\dist\BeefEmu.exe .\testfiles\gba-testroms\arm\arm.gba `
  --bios .\testfiles\gba-bios\bios.bin `
  --test 600 --shot .\arm.png --regs
```

### N64

```powershell
$env:N64_TAP = '60,600,1200'
$env:N64_SHOT = '600,1200'
$env:N64_SHOTDIR = 'D:\shots'
.\dist\BeefEmu.exe 'D:\Roms\game.z64' --test 1200
```

## Project Structure

```text
BeefEmu/
├── BeefProj.toml          # Project, dependencies, libraries, and post-build copy commands
├── BeefSpace.toml         # Beef workspace
├── src/
│   ├── Program.bf         # Argument parsing, SDL3 frontend, controls, and window display
│   ├── Game.bf            # IGame interface and shared pad state
│   ├── FC/                # Famicom / NES
│   ├── SFC/               # Super Famicom / SNES
│   ├── GB/                # Game Boy / Game Boy Color
│   ├── GBA/               # Game Boy Advance
│   ├── N64/               # Nintendo 64
│   ├── PS1/               # PlayStation
│   ├── Vk/                # Vulkan wrapper and self-tests
│   ├── Overlay.bf         # SDL_ttf help panel and notifications
│   └── PixelScale.bf      # CPU scaling filters
├── tools/                 # Test, screenshot, and shader tools
├── testfiles/             # Test ROMs and the open-source GBA BIOS
├── dist/                  # Build output and runtime resources
├── LICENSE                 # Original BeefEmu contributions (MIT)
├── THIRD_PARTY_NOTICES.md   # Third-party sources, assets, and license scope
├── LICENSE-ares.txt
├── LICENSE-parallel-rdp.txt
├── LICENSE-gba-bios.txt
├── LICENSE-xbr.txt
└── LICENSE-sdl.txt
```

## Licenses and Credits

Original BeefEmu contributions are licensed under the MIT license in [`LICENSE`](LICENSE). Third-party portions and assets remain under their original licenses:

- Console-core translations and adaptations derived from ares: ISC license, copyright (c) 2004-2025 ares team, Near et al. See [`LICENSE-ares.txt`](LICENSE-ares.txt).
- N64 RDP code and ParaLLEl-RDP shader logic: MIT license, copyright (c) 2020 Themaister. See [`LICENSE-parallel-rdp.txt`](LICENSE-parallel-rdp.txt).
- xBR-lv2 scaling logic: MIT license, copyright (C) 2011-2016 Hyllian. See [`LICENSE-xbr.txt`](LICENSE-xbr.txt).
- Replacement GBA BIOS used for testing: MIT license, copyright 2020-2021 DenSinH and fleroviux. See [`LICENSE-gba-bios.txt`](LICENSE-gba-bios.txt).
- GBA test ROMs: MIT license, copyright (c) 2019 Julian Smolka. See `testfiles/gba-testroms/LICENSE`.
- SDL3 and SDL_ttf native libraries: zlib license, copyright Sam Lantinga. See [`LICENSE-sdl.txt`](LICENSE-sdl.txt). The Beef bindings are provided by the sibling `libsdl-beef` project.

[`THIRD_PARTY_NOTICES.md`](THIRD_PARTY_NOTICES.md) describes the scope of each third-party component. Commercial ROMs, disc images, proprietary BIOS files, and third-party test data are not relicensed by BeefEmu. Preserve all applicable copyright and license notices when redistributing source, binaries, shaders, or test assets.
