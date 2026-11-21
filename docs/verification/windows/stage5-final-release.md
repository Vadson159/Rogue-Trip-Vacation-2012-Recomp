# Stage 5: final Windows build, cache packaging and report

Date: 2026-11-21. Target: one Windows x64 executable, `Rogue_Trip_Recompiled.exe`,
that runs FullRUS and Rus (`SLUS-00643`, NTSC 60 Hz) and Europe (`SLES-01417`,
PAL 50 Hz) natively.

## Result

| Item | Value |
| --- | --- |
| Package | `Rogue_Trip_Recompiled-0.1.0-win-x64.zip`, 51,969,622 bytes |
| Package SHA-256 | `7b36fb4647eeae4b936cfb2663bf4d253c4025512560943685940d539ad3dab6` |
| Executable | `Rogue_Trip_Recompiled.exe`, 38,310,400 bytes, both native backends linked in |
| Executable SHA-256 | `fe9186815da697d84a384a69614545c95168c458ba1630bffb5caed0889e8a21` |
| Overlay cache | 100 GCC-compiled DLL shards with 100 range indexes, 42,077,319 bytes |
| Package contents | 3,752 files, 156,644,287 bytes unpacked ([manifest](stage5/package-manifest.json)) |
| Source | `1c3ff17`, clean tree. The executable was built from the same runtime sources; the two Stage 5 commits change only build and packaging scripts. |

The package is built from your own disc dumps and contains code generated from
them. It is kept locally under the ignored `dist/` directory and is not published.

## Build

`build.ps1 -BuildType Release` ran on Windows PowerShell 5.1 with RetComM
cmake-clang-v1 1.0.14. All 376 Ninja steps completed.

- Codegen emitted 52 C shards each for `SLUS_006.43` and `SLES_014.17`.
- The AOT cache builder verified 100% of main-EXE calls into overlays for both
  regions (203 of 203 targets each) across MOVIE.BIN and 13 `OVR/*.BIN` files
  per disc. Overlay shard compilation reported 0 failures.

## Cache packaging

The cache for the package was rebuilt from scratch into a clean directory, so
it contains only what the build pipeline produces:

- 97 shards from the 28 disc overlay recipes, matching the 97 recorded on 2026-11-18.
- 3 shards for OpenBIOS kernel RAM (regions `0x00000000`, `0x00002000` and
  `0x0000D000`), compiled from the kernel captures the runtime recorded in
  `build-release/overlay_captures.json` on 2026-11-18, with the new
  `build_overlay_cache.py --extra-captures` option.

Without the kernel shards, a first launch ran 11 to 16 million guest
instructions in the dirty-RAM interpreter while the runtime's TinyCC fallback
was still compiling them. With them, each verification run interpreted 12
instructions in total. `build.ps1` now compiles the build directory's
`overlay_captures.json` kernel captures automatically when the file exists.

`scripts/package-windows.ps1` copies the shards and range indexes but leaves out
generated C sources, compiler locks and ABI markers. It also copies the overlay
toolchain fallback, OpenBIOS, launcher assets, bundled mods and licenses. It
writes a `README.txt`, a `discs/` folder for user dumps, `SHA256SUMS.txt` for
every file and `package-manifest.json`, then creates the ZIP.

## Package verification

`scripts/verify-package.ps1` started the unpacked package once per disc with only
Windows system directories on `PATH` and a fresh working directory. Runs used
OpenBIOS and no controller input.

| Disc | Mode | Region and backend | Overlay DLLs | Frame rate | Interpreted instructions | Result |
| --- | --- | --- | --- | --- | --- | --- |
| FullRUS | Window, OpenGL, 60 s | NTSC-U, `SLUS_006.43` | 100 | 60.0 fps | 12 | Pass |
| Rus | Window, OpenGL, 60 s | NTSC-U, `SLUS_006.43` | 100 | 60.1 fps | 12 | Pass |
| Europe | Window, OpenGL, 60 s | PAL, `SLES_014.17` | 100 | 50.0 fps | 12 | Pass |
| FullRUS | Headless, 30 s | NTSC-U, `SLUS_006.43` | 100 | 183.6 fps (unpaced) | 12 | Pass |
| Rus | Headless, 30 s | NTSC-U, `SLUS_006.43` | 100 | 195.5 fps (unpaced) | 12 | Pass |
| Europe | Headless, 30 s | PAL, `SLES_014.17` | 100 | 174.4 fps (unpaced) | 12 | Pass |

Each run kept running until stopped, advanced frames, and recorded stores from
the game EXE text range `0x800EFA20..0x801C3A20`. In window mode, the picture
changed between the screenshots at 30 and 60 seconds. The paced frame rates
match the disc regions: 60 Hz for `SLUS-00643` and 50 Hz for `SLES-01417`.
Reports: [windowed](stage5/verify-report-windowed.json), [headless](stage5/verify-report-headless.json).

| Disc | 30 s | 60 s |
| --- | --- | --- |
| FullRUS | ![FullRUS at 30 s](stage5/fullrus_30s.png) | ![FullRUS at 60 s](stage5/fullrus_60s.png) |
| Rus | ![Rus at 30 s](stage5/rus_30s.png) | ![Rus at 60 s](stage5/rus_60s.png) |
| Europe | ![Europe at 30 s](stage5/europe_30s.png) | ![Europe at 60 s](stage5/europe_60s.png) |

## Known diagnostic false positive

With native kernel shards, the runtime's freeze detector writes one
`spin_freeze` dump per run, between frames 428 and 1114 (7 to 10 seconds into
the windowed runs). The game is then waiting in a
kernel event loop (`0x000029CC`) during the publisher logos and intro FMV, so
the current function and last store PC stay the same while no interpreted
instructions retire. The FMV keeps playing and frames keep advancing, as the
later screenshots show. The 2026-11-18 [freeze summary](diagnostics/freeze-summary.json)
records the same state at frame 700. The heuristic needs to recognize native
kernel wait loops. Until then, treat these dumps as diagnostic noise during intros.

## Coverage and open items

This report covers the final build, the cache and boot through the intro on all
three discs from the packaged executable. Gameplay coverage remains from the
earlier scripted suites: all 12 FullRUS arenas, the FullRUS campaign from first
victory through save, reload, final boss and credits, and the Rus menus and
XLAX. The full Europe campaign and a scripted gameplay suite on the windowed
Release executable are still open.

## Reproduce

```powershell
.\build.ps1 -UsDisc 'D:\discs\FullRUS.cue' -EuropeDisc 'D:\discs\Europe.cue'
.\scripts\package-windows.ps1
.\scripts\verify-package.ps1 -Package dist\Rogue_Trip_Recompiled-0.1.0-win-x64 -Windowed -Seconds 60
```
