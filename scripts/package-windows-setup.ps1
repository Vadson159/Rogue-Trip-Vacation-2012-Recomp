<#
.SYNOPSIS
    Packages a clean, redistributable Windows x64 Setup Host ZIP under dist/.
.DESCRIPTION
    Run .\build.ps1 -SetupHost first. Stages the game-free setup launcher
    executable (Rogue_Trip_Recompiled.exe), Windows recompiler emitters
    (psxrecomp-game.exe, psxrecomp-bios.exe) with their MinGW runtime DLLs,
    OpenBIOS, launcher assets, bundled mods, project sources, seeds, patches,
    and framework trees (psxrecomp/ and recomp-ui/) with strict gates ensuring
    zero game-derived code, disc images, retail BIOS, or user state enter the
    archive.

    Produces dist\RogueTripRecomp-<version>-windows-x64-setup.zip and a
    matching .sha256 file using psxrecomp/tools/create_release_zip.py for
    portable POSIX ZIP entry paths.
    Works with Windows PowerShell 5.1 and PowerShell 7.
.EXAMPLE
    .\scripts\package-windows-setup.ps1
    .\scripts\package-windows-setup.ps1 -BuildDir build-setup -NoZip
#>
param(
    [string]$BuildDir = "build-setup",
    [string]$OutDir = "dist",
    [string]$RecompilerBuildDir = "psxrecomp\recompiler\build",
    [switch]$NoZip
)

$ErrorActionPreference = "Stop"
$RepoRoot = Split-Path $PSScriptRoot -Parent
. (Join-Path $RepoRoot "env.ps1")

function Write-Utf8NoBom([string]$Path, [string]$Text) {
    [IO.File]::WriteAllText($Path, $Text, (New-Object Text.UTF8Encoding $false))
}

function Get-PeImports([string]$ObjdumpExe, [string]$PePath) {
    $out = & $ObjdumpExe -p $PePath 2>$null
    if ($LASTEXITCODE -ne 0) {
        throw "Failed to inspect PE imports for $PePath using $ObjdumpExe"
    }
    $dlls = @()
    foreach ($line in $out) {
        if ($line -match 'DLL Name:\s*(\S+)') {
            $dlls += $Matches[1].Trim()
        }
    }
    return @($dlls | Sort-Object -Unique)
}

function Test-SystemDll([string]$DllName) {
    return ($DllName -imatch '^(KERNEL32|USER32|GDI32|ADVAPI32|SHELL32|OLE32|OLEAUT32|WS2_32|WINMM|IMM32|SETUPAPI|VERSION|OPENGL32|COMCTL32|COMDLG32|RPCRT4|SHLWAPI|CRYPT32|BCRYPT|IPHLPAPI|NSI|DNSAPI|MSVCRT|UCRTBASE|VCRUNTIME\d*|DBGHELP|HID|CFGMGR32|DINPUT8|API-MS-).*\.DLL$')
}

function Copy-FilteredTree([string]$SourceDir, [string]$DestDir, [string[]]$ExcludeDirNames, [string[]]$ExcludeRelPaths, [string[]]$ExcludeFilePatterns) {
    $srcRoot = (Resolve-Path -LiteralPath $SourceDir).Path.TrimEnd('\', '/')
    New-Item -ItemType Directory -Force $DestDir | Out-Null
    $allFiles = Get-ChildItem -LiteralPath $srcRoot -Recurse -File -Force
    foreach ($file in $allFiles) {
        $rel = $file.FullName.Substring($srcRoot.Length).TrimStart('\', '/')
        $relPosix = $rel -replace '\\', '/'
        $parts = $relPosix.Split('/')

        $skip = $false
        foreach ($part in $parts[0..($parts.Length - 2)]) {
            foreach ($exDir in $ExcludeDirNames) {
                if ($part -like $exDir) { $skip = $true; break }
            }
            if ($skip) { break }
        }
        if ($skip) { continue }

        foreach ($exRel in $ExcludeRelPaths) {
            if ($relPosix -eq $exRel -or $relPosix.StartsWith("$exRel/")) {
                $skip = $true
                break
            }
        }
        if ($skip) { continue }

        foreach ($pat in $ExcludeFilePatterns) {
            if ($file.Name -like $pat) { $skip = $true; break }
        }
        if ($skip) { continue }

        $destPath = Join-Path $DestDir $rel
        $destParent = Split-Path $destPath -Parent
        if (-not (Test-Path -LiteralPath $destParent)) {
            New-Item -ItemType Directory -Force $destParent | Out-Null
        }
        Copy-Item -LiteralPath $file.FullName -Destination $destPath -Force
    }
}

Push-Location $RepoRoot
try {
    $Build = (Resolve-Path -LiteralPath $BuildDir).Path
    $Exe = Join-Path $Build "Rogue_Trip_Recompiled.exe"
    if (-not (Test-Path -LiteralPath $Exe -PathType Leaf)) {
        throw "Missing $Exe. Run .\build.ps1 -SetupHost first."
    }

    $Objdump = Join-Path $env:PSXRECOMP_TOOLCHAIN_DIR "bin\llvm-objdump.exe"
    $Nm = Join-Path $env:PSXRECOMP_TOOLCHAIN_DIR "bin\llvm-nm.exe"
    if (-not (Test-Path -LiteralPath $Objdump -PathType Leaf)) {
        throw "Missing llvm-objdump.exe at $Objdump"
    }
    if (-not (Test-Path -LiteralPath $Nm -PathType Leaf)) {
        throw "Missing llvm-nm.exe at $Nm"
    }

    $Version = (Get-Content -Raw -LiteralPath "VERSION").Trim()
    $StampFile = Join-Path $Build "psx_game_version.txt"
    if (-not (Test-Path -LiteralPath $StampFile -PathType Leaf)) {
        throw "Missing $StampFile. Rebuild with .\build.ps1 -SetupHost."
    }
    $BuiltVersion = (Get-Content -Raw -LiteralPath $StampFile).Trim()
    if ($BuiltVersion -ne $Version) {
        throw "VERSION=$Version does not match binary stamp $BuiltVersion in $StampFile. Rebuild with .\build.ps1 -SetupHost."
    }

    # Gate 1: Setup host executable must NOT contain game-linked dispatch symbols.
    $nmOut = & $Nm $Exe 2>$null
    $gameSyms = @($nmOut | Where-Object { $_ -match '\b(_?psx_game_dispatch|_?psx_dispatch_game_compiled|_?rt_us_|_?rt_eu_)' })
    if ($gameSyms.Count -gt 0) {
        throw "Refusing to package game-linked executable ($($gameSyms.Count) game symbols found, e.g. $($gameSyms[0]))."
    }

    # Gate 2: Setup host executable must import only Windows system DLLs.
    $hostImports = Get-PeImports $Objdump $Exe
    $nonSysHost = @($hostImports | Where-Object { -not (Test-SystemDll $_) })
    if ($nonSysHost.Count -gt 0) {
        throw "Setup host exe imports non-system DLL(s): $($nonSysHost -join ', '). Rebuild with -DPSX_STATIC_RUNTIME=ON."
    }
    Write-Host "[setup-pkg] Verified self-contained Setup Host exe ($($hostImports.Count) system DLL imports, 0 game symbols)" -ForegroundColor Green

    # Gate 3: No baked absolute retail BIOS paths.
    $exeBytes = [IO.File]::ReadAllBytes($Exe)
    $exeText = [Text.Encoding]::ASCII.GetString($exeBytes)
    $bakedBios = @([regex]::Matches($exeText, '[A-Za-z]:[/\\][ -~]*?SCPH1001\.BIN') |
        ForEach-Object { $_.Value } | Sort-Object -Unique)
    if ($bakedBios.Count -gt 0) {
        throw "Setup host exe contains baked absolute BIOS path(s): $($bakedBios -join '; ')"
    }

    # Verify emitters exist.
    $RecompBuild = (Resolve-Path -LiteralPath $RecompilerBuildDir).Path
    $GameBin = Join-Path $RecompBuild "psxrecomp-game.exe"
    $BiosBin = Join-Path $RecompBuild "psxrecomp-bios.exe"
    foreach ($bin in $GameBin, $BiosBin) {
        if (-not (Test-Path -LiteralPath $bin -PathType Leaf)) {
            throw "Missing Windows emitter $bin. Run .\build.ps1 -SetupHost first."
        }
    }

    $Commit = (& git rev-parse HEAD).Trim()
    $ShortCommit = (& git rev-parse --short HEAD).Trim()
    $Name = "RogueTripRecomp-$Version-windows-x64-setup"
    New-Item -ItemType Directory -Force $OutDir | Out-Null
    $OutRoot = (Resolve-Path -LiteralPath $OutDir).Path
    $Stage = Join-Path $OutRoot "stage-setup-windows-x64"
    $Zip = Join-Path $OutRoot "$Name.zip"
    if (Test-Path -LiteralPath $Stage) { Remove-Item -LiteralPath $Stage -Recurse -Force }
    if (Test-Path -LiteralPath $Zip) { Remove-Item -LiteralPath $Zip -Force }
    New-Item -ItemType Directory -Force $Stage | Out-Null

    Write-Host "[setup-pkg] Staging $Name from $Build (commit $ShortCommit)..." -ForegroundColor Yellow

    # 1. Host exe + version stamp.
    Copy-Item -LiteralPath $Exe -Destination $Stage
    Copy-Item -LiteralPath $StampFile -Destination (Join-Path $Stage "psx_game_version.txt")

    # 2. Launcher assets and OpenBIOS.
    foreach ($sub in "assets\fonts", "assets\img") {
        $src = Join-Path $Build $sub
        if (-not (Test-Path -LiteralPath $src -PathType Container)) {
            throw "Missing $src in setup build directory."
        }
        $dst = Join-Path $Stage $sub
        New-Item -ItemType Directory -Force (Split-Path $dst -Parent) | Out-Null
        Copy-Item -LiteralPath $src -Destination $dst -Recurse
    }
    if (Test-Path -LiteralPath (Join-Path $Build "assets\psxrecomp.png")) {
        Copy-Item -LiteralPath (Join-Path $Build "assets\psxrecomp.png") -Destination (Join-Path $Stage "assets\psxrecomp.png")
    }

    $BiosSrc = Join-Path $Build "bios"
    $BiosDst = Join-Path $Stage "bios"
    New-Item -ItemType Directory -Force $BiosDst | Out-Null
    Copy-Item -LiteralPath (Join-Path $BiosSrc "openbios.bin") -Destination $BiosDst
    Copy-Item -LiteralPath (Join-Path $BiosSrc "OpenBIOS.LICENSE") -Destination $BiosDst
    if ((Get-Item -LiteralPath (Join-Path $BiosDst "openbios.bin")).Length -ne 524288) {
        throw "Unexpected openbios.bin size in $BiosDst"
    }

    # 3. Bundled + source mod catalog (excluding per-user state and developer-channel mods).
    $ModsBuildSrc = Join-Path $Build "mods"
    $ModsDst = Join-Path $Stage "mods"
    if (-not (Test-Path -LiteralPath $ModsBuildSrc -PathType Container)) {
        throw "Missing $ModsBuildSrc in setup build directory."
    }
    Copy-FilteredTree $ModsBuildSrc $ModsDst @("installed") @() @("state.toml", "state.toml.tmp")
    if (Test-Path -LiteralPath (Join-Path $RepoRoot "mods") -PathType Container) {
        Copy-FilteredTree (Join-Path $RepoRoot "mods") $ModsDst @("installed") @() @("state.toml", "state.toml.tmp")
    }
    $FilterScript = Join-Path $RepoRoot "psxrecomp\tools\mod_channel_filter.py"
    if (Test-Path -LiteralPath $FilterScript -PathType Leaf) {
        & $PyExe $FilterScript (Join-Path $ModsDst "bundled") (Join-Path $ModsDst "preloaded\packages") (Join-Path $ModsDst "packages")
        if ($LASTEXITCODE -ne 0) { throw "mod_channel_filter.py failed" }
    }
    $devLeft = @(Get-ChildItem -LiteralPath $Stage -Recurse -File -Filter "manifest.toml" -ErrorAction SilentlyContinue |
        Where-Object { (Get-Content -LiteralPath $_.FullName) -match '^\s*channel\s*=\s*"developer"\s*$' })
    if ($devLeft.Count -gt 0) {
        throw "Developer-channel manifest(s) survived pruning: $(($devLeft | ForEach-Object FullName) -join '; ')"
    }

    # 4. Project source files & directories.
    $ProjectFiles = @(
        "CMakeLists.txt",
        "game.toml",
        "VERSION",
        "codegen_setup.c",
        "codegen_setup.h",
        "multi_region_dispatch.c",
        "build.ps1",
        "env.ps1",
        "launch.ps1",
        "build.sh",
        "launch.sh",
        "README.md",
        "LICENSE",
        "THIRD_PARTY_NOTICES.md",
        "catalog_identity.json",
        "framework_pins.txt"
    )
    foreach ($pf in $ProjectFiles) {
        $src = Join-Path $RepoRoot $pf
        if (-not (Test-Path -LiteralPath $src -PathType Leaf)) {
            throw "Missing required project file: $pf"
        }
        Copy-Item -LiteralPath $src -Destination (Join-Path $Stage $pf)
    }
    foreach ($pd in "seeds", "patches", "scripts") {
        $src = Join-Path $RepoRoot $pd
        if (-not (Test-Path -LiteralPath $src -PathType Container)) {
            throw "Missing required project directory: $pd"
        }
        Copy-FilteredTree $src (Join-Path $Stage $pd) @("__pycache__") @() @("*.pyc", "*.pyo")
    }

    # 5. Filtered framework trees (patches are already applied in the working tree).
    Copy-FilteredTree (Join-Path $RepoRoot "psxrecomp") (Join-Path $Stage "psxrecomp") `
        @(".git", "__pycache__", "build", "build-*") `
        @("recompiler/build", "generated") `
        @("*.pyc", "*.pyo", "SDL3-*.tar.gz", "zlib-*.tar.gz", "SCPH*.BIN", "SCPH*.bin")

    Copy-FilteredTree (Join-Path $RepoRoot "recomp-ui") (Join-Path $Stage "recomp-ui") `
        @(".git", "__pycache__", "build", "build-*") `
        @() `
        @("*.pyc", "*.pyo")

    # 6. Stage Windows emitters + transitive non-system MinGW runtime DLLs + SDK descriptor.
    $StageEmittersDir = Join-Path $Stage "psxrecomp\recompiler\build"
    New-Item -ItemType Directory -Force $StageEmittersDir | Out-Null
    Copy-Item -LiteralPath $GameBin -Destination (Join-Path $StageEmittersDir "psxrecomp-game.exe")
    Copy-Item -LiteralPath $BiosBin -Destination (Join-Path $StageEmittersDir "psxrecomp-bios.exe")

    $DllSearchDirs = @(
        (Join-Path $env:PSXRECOMP_TOOLCHAIN_DIR "x86_64-w64-mingw32\bin"),
        (Join-Path $env:PSXRECOMP_TOOLCHAIN_DIR "bin"),
        $RecompBuild
    ) | Where-Object { Test-Path -LiteralPath $_ -PathType Container }

    $queue = New-Object System.Collections.Generic.Queue[string]
    $seen = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    $queue.Enqueue((Join-Path $StageEmittersDir "psxrecomp-game.exe"))
    $queue.Enqueue((Join-Path $StageEmittersDir "psxrecomp-bios.exe"))
    $bundledDlls = @()
    while ($queue.Count -gt 0) {
        $pe = $queue.Dequeue()
        foreach ($dll in (Get-PeImports $Objdump $pe)) {
            if (Test-SystemDll $dll) { continue }
            if (-not $seen.Add($dll)) { continue }
            $found = $null
            foreach ($dir in $DllSearchDirs) {
                $cand = Join-Path $dir $dll
                if (Test-Path -LiteralPath $cand -PathType Leaf) {
                    $found = $cand
                    break
                }
            }
            if (-not $found) {
                throw "Emitter $pe imports non-system DLL '$dll' which was not found in: $($DllSearchDirs -join ', ')"
            }
            $dstDll = Join-Path $StageEmittersDir (Split-Path $found -Leaf)
            Copy-Item -LiteralPath $found -Destination $dstDll -Force
            $bundledDlls += (Split-Path $found -Leaf)
            $queue.Enqueue($dstDll)
        }
    }
    Write-Host "[setup-pkg] Staged Windows emitters + runtime DLL(s): $($bundledDlls -join ', ')" -ForegroundColor Green

    Write-Utf8NoBom (Join-Path $Stage "psxrecomp\retcomm-sdk.json") @"
{
  "cli": "psxrecomp_cli.py",
  "id": "psxrecomp-tools",
  "game_bin": "recompiler/build/psxrecomp-game",
  "bios_bin": "recompiler/build/psxrecomp-bios"
}
"@

    # Verify required OpenBIOS files inside staged framework.
    foreach ($bf in "OpenBIOS.toml", "openbios.bin", "OpenBIOS.LICENSE", "SCPH1001.toml") {
        $bp = Join-Path $Stage "psxrecomp\bios\$bf"
        if (-not (Test-Path -LiteralPath $bp -PathType Leaf)) {
            throw "Missing required framework BIOS file: psxrecomp/bios/$bf"
        }
    }

    # 7. Setup README.
    Write-Utf8NoBom (Join-Path $Stage "README-SETUP.txt") @"
Rogue Trip: Vacation 2012 Recompiled $Version - Windows x64 Setup Package

This archive contains the game-free Setup Host launcher, Windows recompiler
emitters (psxrecomp-game.exe / psxrecomp-bios.exe), OpenBIOS, project sources,
function seeds, and patches.

It does NOT include any game disc image, retail PlayStation BIOS dump,
pre-generated game C sources, compiled game executable, or overlay DLLs.

Option 1 - GUI Setup Wizard (NTSC-U SLUS-00643):
  1. Install Python 3.11+ (available on PATH).
  2. Run Rogue_Trip_Recompiled.exe.
  3. Provide your own legally owned Rogue Trip disc (.cue or Track 01 .bin;
     OpenBIOS is bundled so no retail BIOS is required).
  4. Follow the Generate & rebuild wizard. On first rebuild, the wizard can
     download the portable cmake-clang-v1 toolchain (or use a local pack /
     system CMake + Ninja).

Option 2 - Unified Multi-Region Build (NTSC-U SLUS-00643 + PAL SLES-01417 + AOT cache):
  1. Install Git for Windows, Python 3.11+ (`python -m pip install rabbitizer`),
     and extract the Windows x64 cmake-clang-v1 toolchain pack.
  2. Set `$env:PSXRECOMP_TOOLCHAIN_DIR` to the toolchain root and run:
       .\build.ps1 -UsDisc 'D:\discs\Rogue Trip (USA).cue' -EuropeDisc 'D:\discs\Rogue Trip (Europe).cue'
       .\launch.ps1 -Disc 'D:\discs\Rogue Trip (USA).cue'

Controls:
  Arrow keys = D-pad, Enter / Right Shift = Start / Select,
  X / S / Z / A = Cross / Circle / Square / Triangle, Q / E = L1 / L2, W / R = R1 / R2.

Source: https://github.com/Vadson159/Rogue-Trip-Vacation-2012-Recomp ($Commit)
License: PolyForm Noncommercial 1.0.0 (runtime/project) and MIT (recomp-ui/OpenBIOS).
See LICENSE and THIRD_PARTY_NOTICES.md.
"@

    # 8. Strict cleanliness & copyright audit gates.
    foreach ($forbiddenRelDir in "generated", "disc", "cache", "saves", "psxrecomp\generated") {
        $fullPath = Join-Path $Stage $forbiddenRelDir
        if (Test-Path -LiteralPath $fullPath) {
            throw "Forbidden directory found in stage: $fullPath"
        }
    }
    foreach ($forbiddenAnywhere in ".git", "cache", "saves") {
        $hits = @(Get-ChildItem -LiteralPath $Stage -Recurse -Directory -Force -Filter $forbiddenAnywhere -ErrorAction SilentlyContinue)
        if ($hits.Count -gt 0) {
            throw "Forbidden directory found in stage: $(($hits | ForEach-Object FullName) -join '; ')"
        }
    }

    $forbiddenPatterns = @(
        "SCPH*.BIN", "*.cue", "*.CUE", "*.iso", "*.img", "*.chd",
        "*.state", "SLUS_*", "SLES_*", "SCUS_*", "SCES_*",
        "bios.cfg", "disc.cfg", "rom.cfg", "settings.toml",
        "overlay_captures*.json*", "state.toml", "psx_freeze_*.json", "*.o", "*.a"
    )
    foreach ($pat in $forbiddenPatterns) {
        $hits = @(Get-ChildItem -LiteralPath $Stage -Recurse -File -Force -Filter $pat -ErrorAction SilentlyContinue)
        if ($hits.Count -gt 0) {
            throw "Forbidden file(s) matching '$pat' found in stage: $(($hits | ForEach-Object FullName) -join '; ')"
        }
    }

    # Check .mcd, .so, and keybinds.ini while allowing committed upstream framework defaults/test fixtures.
    $badMcd = @(Get-ChildItem -LiteralPath $Stage -Recurse -File -Force -Filter "*.mcd" -ErrorAction SilentlyContinue |
        Where-Object {
            $rel = $_.FullName.Substring($Stage.Length + 1) -replace '\\', '/'
            -not $rel.StartsWith("psxrecomp/runtime/tests/")
        })
    if ($badMcd.Count -gt 0) {
        throw "Forbidden .mcd file(s) in stage: $(($badMcd | ForEach-Object FullName) -join '; ')"
    }
    $badSo = @(Get-ChildItem -LiteralPath $Stage -Recurse -File -Force -Filter "*.so" -ErrorAction SilentlyContinue |
        Where-Object {
            $rel = $_.FullName.Substring($Stage.Length + 1) -replace '\\', '/'
            -not $rel.StartsWith("psxrecomp/recompiler/lib/ELFIO/tests/")
        })
    if ($badSo.Count -gt 0) {
        throw "Forbidden .so file(s) in stage: $(($badSo | ForEach-Object FullName) -join '; ')"
    }
    $badKeybinds = @(Get-ChildItem -LiteralPath $Stage -Recurse -File -Force -Filter "keybinds.ini" -ErrorAction SilentlyContinue |
        Where-Object {
            $rel = $_.FullName.Substring($Stage.Length + 1) -replace '\\', '/'
            $rel -ne "recomp-ui/keybinds.ini"
        })
    if ($badKeybinds.Count -gt 0) {
        throw "Forbidden keybinds.ini file(s) in stage: $(($badKeybinds | ForEach-Object FullName) -join '; ')"
    }

    $binFiles = @(Get-ChildItem -LiteralPath $Stage -Recurse -File -Force |
        Where-Object { $_.Extension -ieq ".bin" -and $_.Name -ine "openbios.bin" })
    if ($binFiles.Count -gt 0) {
        throw "Unexpected .bin file(s) in stage: $(($binFiles | ForEach-Object FullName) -join '; ')"
    }

    $allowedExes = @("Rogue_Trip_Recompiled.exe", "psxrecomp-game.exe", "psxrecomp-bios.exe")
    $unexpectedExes = @(Get-ChildItem -LiteralPath $Stage -Recurse -File -Force -Filter "*.exe" |
        Where-Object { $allowedExes -notcontains $_.Name })
    if ($unexpectedExes.Count -gt 0) {
        throw "Unexpected .exe file(s) in stage: $(($unexpectedExes | ForEach-Object FullName) -join '; ')"
    }

    $unexpectedDlls = @(Get-ChildItem -LiteralPath $Stage -Recurse -File -Force -Filter "*.dll" |
        Where-Object { -not $_.FullName.StartsWith($StageEmittersDir + "\", [StringComparison]::OrdinalIgnoreCase) })
    if ($unexpectedDlls.Count -gt 0) {
        throw "Unexpected .dll file(s) outside emitter dir: $(($unexpectedDlls | ForEach-Object FullName) -join '; ')"
    }

    # Gate: unguarded CMakeLists.txt source references must exist in the stage.
    $cmlText = Get-Content -LiteralPath (Join-Path $Stage "CMakeLists.txt") -Raw
    $guarded = New-Object 'System.Collections.Generic.HashSet[string]'
    foreach ($m in [regex]::Matches($cmlText, 'if\(EXISTS\s+"\$\{CMAKE_CURRENT_SOURCE_DIR\}/([^"]+)"')) {
        [void]$guarded.Add($m.Groups[1].Value)
    }
    $guardedVars = New-Object 'System.Collections.Generic.HashSet[string]'
    foreach ($m in [regex]::Matches($cmlText, 'EXISTS\s+"\$\{([A-Za-z0-9_]+)\}"')) {
        [void]$guardedVars.Add($m.Groups[1].Value)
    }
    foreach ($m in [regex]::Matches($cmlText, 'set\(\s*([A-Za-z0-9_]+)\s+"\$\{CMAKE_CURRENT_SOURCE_DIR\}/([^"]+)"')) {
        if ($guardedVars.Contains($m.Groups[1].Value)) {
            [void]$guarded.Add($m.Groups[2].Value)
        }
    }
    $missingCml = @()
    foreach ($m in [regex]::Matches($cmlText, '\$\{CMAKE_CURRENT_SOURCE_DIR\}/([^"\s\)]+)')) {
        $rel = $m.Groups[1].Value
        if ($rel -match '[\*\?\$]') { continue }
        if ($guarded.Contains($rel)) { continue }
        if (-not (Test-Path -LiteralPath (Join-Path $Stage $rel))) {
            $missingCml += $rel
        }
    }
    if ($missingCml.Count -gt 0) {
        throw "CMakeLists.txt references unguarded path(s) missing from stage: $(($missingCml | Sort-Object -Unique) -join ', ')"
    }

    $stagedFiles = @(Get-ChildItem -LiteralPath $Stage -Recurse -File)
    $stagedBytes = ($stagedFiles | Measure-Object Length -Sum).Sum
    Write-Host ("[setup-pkg] Clean audit passed: {0} files, {1:N1} MiB staged" -f $stagedFiles.Count, ($stagedBytes / 1MB)) -ForegroundColor Green

    if (-not $NoZip) {
        Write-Host "[setup-pkg] Writing portable ZIP $Zip..." -ForegroundColor Yellow
        $ZipTool = Join-Path $RepoRoot "psxrecomp\tools\create_release_zip.py"
        & $PyExe $ZipTool --source $Stage --output $Zip
        if ($LASTEXITCODE -ne 0) { throw "create_release_zip.py failed" }
        $ZipHash = (Get-FileHash -Algorithm SHA256 -LiteralPath $Zip).Hash.ToLower()
        Write-Utf8NoBom "$Zip.sha256" "$ZipHash  $Name.zip`n"
        Write-Host ("[setup-pkg] {0} ({1:N1} MiB) sha256={2}" -f $Zip, ((Get-Item -LiteralPath $Zip).Length / 1MB), $ZipHash) -ForegroundColor Green
    }
} finally {
    Pop-Location
}
