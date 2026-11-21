<#
.SYNOPSIS
    Smoke-tests a packaged Windows build with each disc variant.
.DESCRIPTION
    Starts the packaged Rogue_Trip_Recompiled.exe headless, or in a window with
    -Windowed, with only Windows system directories on PATH and a fresh working
    directory per disc. It samples the runtime's freeze heartbeat halfway and at
    the end of -Seconds, then stops the process. It records the boot region,
    native backend, overlay cache inventory, frame rate, game-EXE stores and any
    freeze-detector dumps. Windowed runs also save two screenshots and check
    that the picture changes between them. Headless runs get no controller
    input, so they stop wherever the game waits for a button.
    Writes verify-report-<mode>.json beside the package folder.
.EXAMPLE
    .\scripts\verify-package.ps1 -Package dist\Rogue_Trip_Recompiled-0.1.0-win-x64
    .\scripts\verify-package.ps1 -Package dist\Rogue_Trip_Recompiled-0.1.0-win-x64 -Windowed -Seconds 60
#>
param(
    [Parameter(Mandatory = $true)][string]$Package,
    [string]$GameFiles = "",
    [ValidateRange(10, 600)][int]$Seconds = 45,
    [switch]$Windowed
)

$ErrorActionPreference = "Stop"
$RepoRoot = Split-Path $PSScriptRoot -Parent
$Package = (Resolve-Path -LiteralPath $Package).Path
$Exe = Join-Path $Package "Rogue_Trip_Recompiled.exe"
if (-not (Test-Path -LiteralPath $Exe)) { throw "Missing $Exe" }
if (-not $GameFiles) { $GameFiles = $env:ROGUETRIP_GAME_FILES }
if (-not $GameFiles) { $GameFiles = Join-Path (Split-Path $RepoRoot -Parent) "_game_files" }

$Discs = @(
    @{ Variant = "FullRUS"; Serial = "SLUS-00643"; Region = "NTSC-U"; Backend = "SLUS_006.43" },
    @{ Variant = "Rus";     Serial = "SLUS-00643"; Region = "NTSC-U"; Backend = "SLUS_006.43" },
    @{ Variant = "Europe";  Serial = "SLES-01417"; Region = "PAL";    Backend = "SLES_014.17" }
)

$Mode = if ($Windowed) { "windowed" } else { "headless" }
$WorkRoot = Join-Path (Split-Path $Package -Parent) "verify-runs\$Mode"

Add-Type -AssemblyName System.Drawing
Add-Type @"
using System; using System.Runtime.InteropServices;
public static class RtWin {
  [StructLayout(LayoutKind.Sequential)] public struct RECT { public int L, T, R, B; }
  [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr h, out RECT r);
  [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
}
"@

function Save-WindowShot($Process, [string]$Path) {
    $Process.Refresh()
    $h = $Process.MainWindowHandle
    if ($h -eq [IntPtr]::Zero) { return $false }
    [RtWin]::SetForegroundWindow($h) | Out-Null
    Start-Sleep -Milliseconds 400
    $r = New-Object RtWin+RECT
    if (-not [RtWin]::GetWindowRect($h, [ref]$r)) { return $false }
    $w = $r.R - $r.L; $hgt = $r.B - $r.T
    if ($w -le 0 -or $hgt -le 0) { return $false }
    $bmp = New-Object Drawing.Bitmap $w, $hgt
    $g = [Drawing.Graphics]::FromImage($bmp)
    $g.CopyFromScreen($r.L, $r.T, 0, 0, $bmp.Size)
    $bmp.Save($Path, [Drawing.Imaging.ImageFormat]::Png)
    $g.Dispose(); $bmp.Dispose()
    return $true
}

# Game EXE text segment shared by both backends (load 0x800EFA20, size 0xD4000).
# Hex literals above 0x7FFFFFFF are negative Int32 in Windows PowerShell 5.1.
$TextLo = [Convert]::ToUInt32("800EFA20", 16); $TextHi = [Convert]::ToUInt32("801C3A20", 16)
New-Item -ItemType Directory -Force $WorkRoot | Out-Null
$SysPath = "$env:SystemRoot\System32;$env:SystemRoot;$env:SystemRoot\System32\Wbem"

function Read-Heartbeat([string]$Path) {
    for ($i = 0; $i -lt 10; $i++) {
        try { return Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json } catch { Start-Sleep -Milliseconds 200 }
    }
    return $null
}

$Results = @()
foreach ($d in $Discs) {
    $stem = "Rogue Trip - Vacation 2012 ($($d.Variant))"
    $cue = Join-Path $GameFiles "$stem\$stem.cue"
    if (-not (Test-Path -LiteralPath $cue)) {
        Write-Warning "Skipping $($d.Variant): $cue not found"
        $Results += [ordered]@{ variant = $d.Variant; status = "skipped"; reason = "disc not found" }
        continue
    }
    $work = Join-Path $WorkRoot $d.Variant
    if (Test-Path -LiteralPath $work) { Remove-Item -LiteralPath $work -Recurse -Force }
    New-Item -ItemType Directory -Force $work | Out-Null
    $out = Join-Path $work "stdout.txt"
    $err = Join-Path $work "stderr.txt"
    $hb = Join-Path $work "psx_freeze_heartbeat.json"

    Write-Host "[verify] $($d.Variant): $Seconds s $Mode run" -ForegroundColor Yellow
    $savedPath = $env:Path
    $env:Path = $SysPath
    $env:PSX_OVERLAY_CACHE_INVENTORY = "1"
    try {
        $proc = Start-Process -FilePath $Exe -WorkingDirectory $work -PassThru -WindowStyle Hidden `
            -RedirectStandardOutput $out -RedirectStandardError $err `
            -ArgumentList (@(if (-not $Windowed) { "--headless" }) + @("--no-launcher", "--disc", "`"$cue`"", "--memcard-dir", "`"$(Join-Path $work 'saves')`""))
    } finally {
        $env:Path = $savedPath
        Remove-Item Env:PSX_OVERLAY_CACHE_INVENTORY -ErrorAction SilentlyContinue
    }

    $half = [int]($Seconds / 2)
    Start-Sleep -Seconds $half
    $hb1 = Read-Heartbeat $hb
    $t1 = Get-Date
    $shots = @()
    if ($Windowed -and -not $proc.HasExited) {
        $p1 = Join-Path $work "screenshot-1.png"
        if (Save-WindowShot $proc $p1) { $shots += $p1 }
    }
    Start-Sleep -Seconds ($Seconds - $half)
    $hb2 = Read-Heartbeat $hb
    $t2 = Get-Date
    if ($Windowed -and -not $proc.HasExited) {
        $p2 = Join-Path $work "screenshot-2.png"
        if (Save-WindowShot $proc $p2) { $shots += $p2 }
    }
    $pictureChanges = $null
    if ($shots.Count -eq 2) {
        $pictureChanges = (Get-FileHash $shots[0]).Hash -ne (Get-FileHash $shots[1]).Hash
    }
    $alive = -not $proc.HasExited
    $exitCode = $null
    if ($alive) { Stop-Process -Id $proc.Id -Force; $proc.WaitForExit() } else { $exitCode = $proc.ExitCode }
    Start-Sleep -Milliseconds 500

    $log = ""
    foreach ($f in $err, $out) { if (Test-Path -LiteralPath $f) { $log += (Get-Content -LiteralPath $f -Raw) + "`n" } }
    $m = [regex]::Match($log, 'overlay cache scan: (\d+) shared library')
    $regionLine = ([regex]::Match($log, 'psxrecomp: disc region [^\r\n]*')).Value
    $backendLine = ([regex]::Match($log, 'roguetrip: selected native backend [^\r\n]*')).Value
    $fps = $null
    if ($hb1 -and $hb2) {
        $fps = [math]::Round(($hb2.frame_count - $hb1.frame_count) / ($t2 - $t1).TotalSeconds, 1)
    }
    $storePcs = @()
    if ($hb2) { $storePcs = @($hb2.last_store_pc) + @($hb2.ring | ForEach-Object { $_.store_pc }) }
    $gamePcs = @($storePcs | Where-Object { $v = [Convert]::ToUInt32($_, 16); $v -ge $TextLo -and $v -lt $TextHi })
    $inGame = $gamePcs.Count -gt 0
    $wedges = @(Get-ChildItem -LiteralPath $work -Filter "psx_freeze_dump_*.json" -ErrorAction SilentlyContinue | ForEach-Object {
        $dump = Get-Content -LiteralPath $_.FullName -Raw | ConvertFrom-Json
        [ordered]@{ kind = $dump.wedge_kind_name; frame = $dump.frame_count; current_func = $dump.current_func; last_store_pc = $dump.last_store_pc }
    })

    $checks = [ordered]@{
        still_running   = $alive
        region          = $regionLine -match [regex]::Escape("$($d.Region) (serial $($d.Serial))")
        backend         = $backendLine -match [regex]::Escape($d.Backend)
        overlay_cache   = ($m.Success -and [int]$m.Groups[1].Value -gt 0)
        frames_advance  = ($hb1 -and $hb2 -and $hb2.frame_count -gt $hb1.frame_count)
        guest_in_game   = $inGame
    }
    if ($Windowed) { $checks.picture_changes = [bool]$pictureChanges }
    $ok = -not ($checks.Values -contains $false)
    $Results += [ordered]@{
        variant           = $d.Variant
        disc              = Split-Path $cue -Leaf
        status            = if ($ok) { "pass" } else { "fail" }
        checks            = $checks
        region_line       = $regionLine
        backend_line      = $backendLine
        overlay_dlls      = if ($m.Success) { [int]$m.Groups[1].Value } else { 0 }
        frame_count       = if ($hb2) { $hb2.frame_count } else { $null }
        frames_per_second = $fps
        game_store_pcs    = @($gamePcs | Sort-Object -Unique)
        wedge_dumps       = $wedges
        dirty_ram_insns   = if ($hb2) { $hb2.dirty_ram_insns } else { $null }
        screenshots       = $shots
        exit_code         = $exitCode
    }
    $color = if ($ok) { "Green" } else { "Red" }
    Write-Host ("[verify] {0}: {1}  dlls={2} frames={3} fps={4} wedges={5}" -f $d.Variant, $Results[-1].status.ToUpper(), $Results[-1].overlay_dlls, $Results[-1].frame_count, $fps, (($wedges | ForEach-Object { $_.kind + '@' + $_.frame }) -join ',')) -ForegroundColor $color
}

$Report = [ordered]@{
    package      = Split-Path $Package -Leaf
    verified_utc = (Get-Date).ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ssZ")
    mode         = $Mode
    seconds      = $Seconds
    path         = "Windows system directories only"
    results      = $Results
}
$ReportPath = Join-Path (Split-Path $Package -Parent) "verify-report-$Mode.json"
[IO.File]::WriteAllText($ReportPath, ($Report | ConvertTo-Json -Depth 6), (New-Object Text.UTF8Encoding $false))
Write-Host "[verify] Report: $ReportPath"
if ($Results | Where-Object { $_.status -eq "fail" }) { exit 1 }
