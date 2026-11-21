<#
.SYNOPSIS
    Packages a built Windows Release runtime and its ahead-of-time overlay cache
    into a self-contained folder and ZIP under dist/.
.DESCRIPTION
    Run .\build.ps1 first. The package holds Rogue_Trip_Recompiled.exe, the
    native overlay DLL cache (.dll + .ranges only), the runtime overlay toolchain,
    OpenBIOS, launcher assets, bundled mods, licenses and a SHA-256 manifest.
    It contains code generated from your own disc dumps. Keep it for personal use.
    Works with Windows PowerShell 5.1 and PowerShell 7.
.EXAMPLE
    .\scripts\package-windows.ps1
    .\scripts\package-windows.ps1 -BuildDir build-release -NoZip
    .\scripts\package-windows.ps1 -CacheDir D:\aot-clean\cache
#>
param(
    [string]$BuildDir = "build-release",
    [string]$OutDir = "dist",
    # Overlay cache root to package. Defaults to <BuildDir>\cache. Point it at a
    # cache built by scripts/build_overlay_cache.py into a clean --build-dir to
    # leave out shards the runtime compiled during local play.
    [string]$CacheDir = "",
    [switch]$NoZip
)

$ErrorActionPreference = "Stop"
$RepoRoot = Split-Path $PSScriptRoot -Parent
Set-Location $RepoRoot

function Write-Utf8NoBom([string]$Path, [string]$Text) {
    [IO.File]::WriteAllText($Path, $Text, (New-Object Text.UTF8Encoding $false))
}

$Build = (Resolve-Path -LiteralPath $BuildDir).Path
$Exe = Join-Path $Build "Rogue_Trip_Recompiled.exe"
if (-not (Test-Path -LiteralPath $Exe -PathType Leaf)) {
    throw "Missing $Exe. Run .\build.ps1 first."
}

$Version = (Get-Content -Raw VERSION).Trim()
$Commit = (& git rev-parse HEAD).Trim()
$Dirty = [bool](& git status --porcelain --ignore-submodules=all)
$Name = "Rogue_Trip_Recompiled-$Version-win-x64"
New-Item -ItemType Directory -Force $OutDir | Out-Null
$OutRoot = (Resolve-Path -LiteralPath $OutDir).Path
$Stage = Join-Path $OutRoot $Name
$Zip = "$Stage.zip"
if (Test-Path -LiteralPath $Stage) { Remove-Item -LiteralPath $Stage -Recurse -Force }
if (Test-Path -LiteralPath $Zip) { Remove-Item -LiteralPath $Zip -Force }
New-Item -ItemType Directory -Force $Stage | Out-Null

Write-Host "[package] Staging $Name from $Build" -ForegroundColor Yellow

# Runtime executable and the directories it resolves next to itself.
Copy-Item -LiteralPath $Exe -Destination $Stage
foreach ($dir in "assets", "bios", "mods", "overlay_toolchain") {
    $src = Join-Path $Build $dir
    if (-not (Test-Path -LiteralPath $src)) { throw "Missing $src in the build directory." }
    Copy-Item -LiteralPath $src -Destination $Stage -Recurse
}

# Ahead-of-time overlay cache: only the loadable shards and their range indexes.
# Generated C sources, compiler locks and ABI markers stay out of the package.
$CacheSrc = if ($CacheDir) { (Resolve-Path -LiteralPath $CacheDir).Path } else { Join-Path $Build "cache" }
$CacheFiles = @(Get-ChildItem -LiteralPath $CacheSrc -Recurse -File |
    Where-Object { $_.Extension -in ".dll", ".ranges" })
foreach ($file in $CacheFiles) {
    $rel = $file.FullName.Substring($CacheSrc.Length).TrimStart('\', '/')
    $dest = Join-Path (Join-Path $Stage "cache") $rel
    New-Item -ItemType Directory -Force (Split-Path $dest -Parent) | Out-Null
    Copy-Item -LiteralPath $file.FullName -Destination $dest
}
$DllFiles = @($CacheFiles | Where-Object { $_.Extension -eq ".dll" })
$RangeFiles = @($CacheFiles | Where-Object { $_.Extension -eq ".ranges" })
if ($DllFiles.Count -eq 0) { throw "The overlay cache in $CacheSrc has no DLL shards." }
foreach ($dll in $DllFiles) {
    $ranges = [IO.Path]::ChangeExtension($dll.FullName, ".ranges")
    if (-not (Test-Path -LiteralPath $ranges)) { throw "Shard without range index: $($dll.FullName)" }
}
$CacheDirs = @($DllFiles | ForEach-Object {
    $_.DirectoryName.Substring($CacheSrc.Length).TrimStart('\', '/') -replace '\\', '/'
} | Sort-Object -Unique)

# game.toml: point the disc list at a discs/ folder beside the executable.
$Toml = Get-Content -LiteralPath (Join-Path $Build "game.toml") -Raw
$Toml = $Toml -replace '"(\.\./)+_game_files/', '"discs/'
Write-Utf8NoBom (Join-Path $Stage "game.toml") $Toml
New-Item -ItemType Directory -Force (Join-Path $Stage "discs") | Out-Null
Write-Utf8NoBom (Join-Path $Stage "discs\README.txt") @"
Put your own disc dumps here, each CUE beside its BIN tracks:

  discs\Rogue Trip - Vacation 2012 (FullRUS)\Rogue Trip - Vacation 2012 (FullRUS).cue
  discs\Rogue Trip - Vacation 2012 (Rus)\Rogue Trip - Vacation 2012 (Rus).cue
  discs\Rogue Trip - Vacation 2012 (Europe)\Rogue Trip - Vacation 2012 (Europe).cue

Any other location works too: drop a .cue onto the launcher or pass --disc <path>.
"@

Copy-Item -LiteralPath "LICENSE", "THIRD_PARTY_NOTICES.md" -Destination $Stage
Write-Utf8NoBom (Join-Path $Stage "README.txt") @"
Rogue Trip: Vacation 2012 Recompiled $Version (Windows x64)

One executable runs both native backends:
  SLUS-00643  NTSC-U 60 Hz  FullRUS, Rus and stock USA discs
  SLES-01417  PAL 50 Hz     Europe disc

Start Rogue_Trip_Recompiled.exe and pick a disc in the launcher, or run
  Rogue_Trip_Recompiled.exe --disc "D:\discs\Rogue Trip.cue" --no-launcher

cache\              ahead-of-time native overlay DLLs ($($DllFiles.Count) shards)
overlay_toolchain\  fallback compiler for overlays missing from the cache
bios\               OpenBIOS (no retail BIOS needed)
saves\              memory cards, created on first save

Controls: arrows = D-pad, Enter / Right Shift = Start / Select,
X / S / Z / A = Cross / Circle / Square / Triangle, Q / E = L1 / L2, W / R = R1 / R2.

Source: https://github.com/Vadson159/Rogue-Trip-Vacation-2012-Recomp ($Commit)
License: PolyForm Noncommercial 1.0.0. See LICENSE and THIRD_PARTY_NOTICES.md.
"@

# Manifest: every file with its SHA-256, plus a JSON summary.
$Files = @(Get-ChildItem -LiteralPath $Stage -Recurse -File | Sort-Object FullName)
$Sums = foreach ($f in $Files) {
    $rel = $f.FullName.Substring($Stage.Length + 1) -replace '\\', '/'
    "{0}  {1}" -f (Get-FileHash -Algorithm SHA256 -LiteralPath $f.FullName).Hash.ToLower(), $rel
}
Write-Utf8NoBom (Join-Path $Stage "SHA256SUMS.txt") (($Sums -join "`n") + "`n")

$ExeHash = (Get-FileHash -Algorithm SHA256 -LiteralPath (Join-Path $Stage "Rogue_Trip_Recompiled.exe")).Hash.ToLower()
$TotalBytes = ($Files | Measure-Object Length -Sum).Sum
$Manifest = [ordered]@{
    name              = $Name
    version           = $Version
    source_commit     = $Commit
    source_dirty      = $Dirty
    packaged_utc      = (Get-Date).ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ssZ")
    executable        = "Rogue_Trip_Recompiled.exe"
    executable_sha256 = $ExeHash
    executable_bytes  = (Get-Item -LiteralPath $Exe).Length
    backends          = @("SLUS-00643 (NTSC-U 60 Hz: FullRUS, Rus, USA)", "SLES-01417 (PAL 50 Hz: Europe)")
    overlay_cache     = [ordered]@{
        dll_shards    = $DllFiles.Count
        range_indexes = $RangeFiles.Count
        directories   = $CacheDirs
        bytes         = ($CacheFiles | Measure-Object Length -Sum).Sum
    }
    file_count        = $Files.Count + 2
    total_bytes       = $TotalBytes
}
Write-Utf8NoBom (Join-Path $Stage "package-manifest.json") ($Manifest | ConvertTo-Json -Depth 5)

Write-Host ("[package] {0} files, {1:N1} MiB, {2} overlay DLL shards" -f ($Files.Count + 2), ($TotalBytes / 1MB), $DllFiles.Count) -ForegroundColor Green

if (-not $NoZip) {
    Write-Host "[package] Writing $Zip" -ForegroundColor Yellow
    Compress-Archive -Path $Stage -DestinationPath $Zip -CompressionLevel Optimal
    $ZipHash = (Get-FileHash -Algorithm SHA256 -LiteralPath $Zip).Hash.ToLower()
    Write-Utf8NoBom "$Zip.sha256" "$ZipHash  $Name.zip`n"
    Write-Host ("[package] {0} ({1:N1} MiB) sha256={2}" -f $Zip, ((Get-Item -LiteralPath $Zip).Length / 1MB), $ZipHash) -ForegroundColor Green
}
