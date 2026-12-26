#requires -Version 5.1
<#
.SYNOPSIS
  Word timings for a song (SKILL.md step 2) using scripts\transcribe.py.

.DESCRIPTION
  Finds a Python 3.10-3.12, creates a private venv once (at <root>\.venv-timing),
  installs scripts\requirements.txt into it once, then runs transcribe.py:
  Demucs separates the vocals, faster-whisper reads them twice (vocals + full mix).

  Output: <root>\timing\<song name>\words.txt  (the printed word@seconds lines)

.EXAMPLE
  powershell -NoProfile -ExecutionPolicy Bypass -File scripts\timing.ps1 -Song "C:\songs\my song.mp3" -Lang hi
.EXAMPLE
  powershell -NoProfile -ExecutionPolicy Bypass -File scripts\timing.ps1 -Song my.mp3 -Lang hi -Reinstall
#>
[CmdletBinding()]
param(
  [Parameter(Mandatory = $true, Position = 0)]
  [string]$Song,
  [string]$Lang = 'hi',
  [string]$OutDir,
  [switch]$Reinstall,
  [string]$Root = ''
)

$ErrorActionPreference = 'Stop'
# $PSScriptRoot is empty inside the param() block when run with -File, so resolve the root here.
if (-not $Root) { $Root = Split-Path -Parent $MyInvocation.MyCommand.Path | Split-Path -Parent }
$Root = [IO.Path]::GetFullPath($Root).TrimEnd('\', '/')
function Say([string]$Text, [string]$Color = 'White') { Write-Host "[voxel] $Text" -ForegroundColor $Color }
function Step([string]$Text) { Write-Host ''; Write-Host ("== {0}" -f $Text) -ForegroundColor Cyan }
function Fail([string]$Text) { Write-Host "[voxel] ERROR: $Text" -ForegroundColor Red; exit 1 }

if (-not (Get-Command ffmpeg -ErrorAction SilentlyContinue)) { Fail "ffmpeg not found. Install FFmpeg: winget install Gyan.FFmpeg" }
if (-not (Test-Path -LiteralPath $Song)) { Fail "Song not found: $Song" }
$Song = (Resolve-Path -LiteralPath $Song).Path
$script = Join-Path $Root 'scripts\transcribe.py'
$req = Join-Path $Root 'scripts\requirements.txt'
$venv = Join-Path $Root '.venv-timing'
if (-not $OutDir) { $OutDir = Join-Path $Root ('timing\' + [IO.Path]::GetFileNameWithoutExtension($Song)) }

# The skill needs Python 3.10-3.12; pick one of those, not whatever python is first on PATH.
function Find-Python {
  $cands = @()
  if (Get-Command py -ErrorAction SilentlyContinue) {
    foreach ($v in @('3.12', '3.11', '3.10')) {
      try { $p = & py -$v -c "import sys;print(sys.executable)" 2>$null; if ($LASTEXITCODE -eq 0 -and $p) { $cands += "$p".Trim() } } catch { }
    }
  }
  foreach ($v in @('3.12', '3.11', '3.10')) {
    $c = Get-Command "python$v" -ErrorAction SilentlyContinue; if ($c) { $cands += $c.Source }
  }
  $seen = @{}
  foreach ($c in $cands) {
    if (-not $c -or $seen.ContainsKey($c.ToLower()) -or -not (Test-Path -LiteralPath $c)) { continue }
    $seen[$c.ToLower()] = $true
    $ver = & $c -c "import sys;print('%d.%d'%sys.version_info[:2])" 2>$null
    if ($LASTEXITCODE -eq 0 -and "$ver" -match '^3\.(10|11|12)$') { return $c }
  }
  return $null
}

if ($Reinstall -and (Test-Path -LiteralPath $venv)) {
  Step "Removing old timing environment"
  Remove-Item -LiteralPath $venv -Recurse -Force
}

$vpy = Join-Path $venv 'Scripts\python.exe'
$stamp = Join-Path $venv '.requirements.sha256'
$reqHash = (Get-FileHash -LiteralPath $req -Algorithm SHA256).Hash
if (-not (Test-Path -LiteralPath $vpy)) {
  Step "Create timing environment (Python 3.10-3.12 venv, once)"
  $base = Find-Python
  if (-not $base) { Fail "No Python 3.10, 3.11 or 3.12 found. Install one, e.g.: winget install Python.Python.3.11" }
  Say "Using $base"
  & $base -m venv $venv
  if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $vpy)) { Fail "Could not create the venv at $venv" }
}
if (-not (Test-Path -LiteralPath $stamp) -or ((Get-Content -LiteralPath $stamp -Raw).Trim() -ne $reqHash)) {
  Step "Install demucs + faster-whisper (once, takes a few minutes)"
  & $vpy -m pip install --disable-pip-version-check -q --upgrade pip
  & $vpy -m pip install --disable-pip-version-check -r $req
  if ($LASTEXITCODE -ne 0) { Fail "pip install failed. Check the network, then re-run." }
  Set-Content -LiteralPath $stamp -Value $reqHash -Encoding ASCII
}

Step "Transcribe '$([IO.Path]::GetFileName($Song))' (language: $Lang)"
Say "Demucs + faster-whisper on CPU: can take several minutes for a 1-minute song." 'Yellow'
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
$words = Join-Path $OutDir 'words.txt'
# Python emits progress on stderr. Check its exit status after both output streams have been saved.
$oldErrorPreference = $ErrorActionPreference
$oldConsoleEncoding = [Console]::OutputEncoding
try {
  $ErrorActionPreference = 'Continue'
  [Console]::OutputEncoding = [Text.Encoding]::UTF8
  & $vpy -X utf8 -u $script $Song $Lang $OutDir 2>&1 |
    ForEach-Object { $_.ToString() } |
    Tee-Object -FilePath $words |
    ForEach-Object { Write-Host $_ }
  if ($LASTEXITCODE -ne 0) { Fail "transcribe.py failed (log: $words)" }
} finally {
  [Console]::OutputEncoding = $oldConsoleEncoding
  $ErrorActionPreference = $oldErrorPreference
}
Step "Done"
Say "Word timings: $words" 'Green'
Say "Compare the VOCALS and FULL MIX passes; where they differ, ask the person for the lyric. Spelling comes from their lyrics, time from this file." 'Green'
