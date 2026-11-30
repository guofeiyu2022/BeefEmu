# Third-Party Notices

BeefEmu includes translations, adaptations, and derived assets from the projects listed below. The original copyright and license notices are retained. The `LICENSE` file applies only to original BeefEmu contributions; it does not replace or relicense third-party material.

## ares

Upstream: https://github.com/ares-emulator/ares

Portions of the console cores under `src/FC`, `src/SFC`, `src/GB`, `src/GBA`, `src/N64`, and `src/PS1` are translated from C++ to Beef and adapted from ares. They were modified for the BeefEmu frontend, scheduler, and platform integration. Individual source files identify the relevant ares components where applicable.

Copyright (c) 2004-2025 ares team, Near et al.

Licensed under the ISC license. The complete upstream notice is retained in [`LICENSE-ares.txt`](LICENSE-ares.txt). That file also contains notices for other upstream components; those additional notices apply only if corresponding third-party code is included.

BeefEmu is not an official ares release and is not affiliated with or endorsed by the ares authors.

## ParaLLEl-RDP

Upstream: https://github.com/libretro/parallel-rdp

The N64 CPU and GPU RDP implementations, related lookup tables and VI filters, and the generated ParaLLEl-RDP shader bank include code or shader logic derived from ParaLLEl-RDP and modified for BeefEmu. Relevant files include `src/N64/Rdp*.bf`, `src/N64/GpuRdp.bf`, `src/N64/ViFilter.bf`, `src/N64/ViLutData.bf`, and `tools/vi.comp`.

Copyright (c) 2020 Themaister

Licensed under the MIT license. See [`LICENSE-parallel-rdp.txt`](LICENSE-parallel-rdp.txt).

## xBR

Upstream: https://github.com/libretro/glsl-shaders

The xBR scaling algorithm in `tools/xbr.comp` and its GPU integration in `src/GpuXbr.bf` are derived from Hyllian's xBR-lv2 shader in libretro/glsl-shaders and modified for BeefEmu.

Copyright (C) 2011-2016 Hyllian - sergiogdb@gmail.com

Licensed under the MIT license. See [`LICENSE-xbr.txt`](LICENSE-xbr.txt). The full notice is also retained in `tools/xbr.comp`.

## SDL3 and SDL_ttf

SDL3 upstream: https://github.com/libsdl-org/SDL

SDL_ttf upstream: https://github.com/libsdl-org/SDL_ttf

BeefEmu links against SDL3 and SDL_ttf and may redistribute their native Windows DLLs. The Beef bindings are provided by the separate `libsdl-beef` dependency and are not relicensed by this notice.

SDL3:

Copyright (C) 1997-2026 Sam Lantinga <slouken@libsdl.org>

SDL_ttf:

Copyright (C) 1997-2025 Sam Lantinga <slouken@libsdl.org>

Both native libraries use the zlib license. See [`LICENSE-sdl.txt`](LICENSE-sdl.txt).

## Replacement GBA BIOS

`testfiles/gba-bios/bios.bin` is an open-source replacement BIOS written by DenSinH and fleroviux. It is intended for testing and is not a high-accuracy replacement for the original BIOS.

Copyright 2020 - 2021 DenSinH and fleroviux

Licensed under the MIT license. See [`LICENSE-gba-bios.txt`](LICENSE-gba-bios.txt) and the copy in `testfiles/gba-bios/LICENSE`.

## GBA test ROMs

The test ROMs under `testfiles/gba-testroms` are from jsmolka/gba-tests.

Copyright (c) 2019 Julian Smolka

Licensed under the MIT license. The original notice is retained in `testfiles/gba-testroms/LICENSE`.

## Test data, ROMs, and BIOS files

Commercial game ROMs, disc images, and proprietary BIOS files are not included and are not covered by the BeefEmu license. Third-party test ROMs, logs, screenshots, and other test data retain their original authorship and licensing. Do not redistribute such material unless its license or other authorization permits it.
