#requires -Version 5.1
<#
.SYNOPSIS
  Automation for the voxel-song-video skill (Windows PowerShell 5.1+).

.DESCRIPTION
  Turns the manual steps of SKILL.md into one command each:
    new     copy a template into a new project, put the song in, set the duration
    stills  one still per scene + a storyboard.jpg contact sheet (for approval)
    check   one still per second + check.jpg (cropped / hidden / unreadable)
    render  npx hyperframes render, then verify the mp4 and make a small share copy
    list    print the scene start times found in film.js

  "flow" runs new -> stills.  "all" runs new -> stills -> check -> render.

  It never renders without -Force or -Yes: the storyboard must be approved first.

.EXAMPLE
  powershell -NoProfile -ExecutionPolicy Bypass -File scripts\render.ps1 new -Name my-song -Song "C:\songs\my song.mp3"
.EXAMPLE
  powershell -NoProfile -ExecutionPolicy Bypass -File scripts\render.ps1 stills -Name my-song
.EXAMPLE
  powershell -NoProfile -ExecutionPolicy Bypass -File scripts\render.ps1 render -Name my-song -Force
#>
[CmdletBinding()]
param(
  [Parameter(Position = 0)]
  [ValidateSet('new', 'stills', 'check', 'render', 'flow', 'all', 'list')]
  [string]$Command = 'flow',
  [string]$Name,
  [string]$Song,
  [ValidateSet('sky', 'city')]
  [string]$Template = 'sky',
  [double]$Duration = 0,
  [string]$Times,
  [int]$TileWidth = 300,
  [int]$Columns = 6,
  [switch]$Force,
  [switch]$Yes,
  [string]$Root = '',
  [string]$OutDir = ''
)

# Native programs (npx, ffmpeg) write progress to stderr; in Windows PowerShell that must not be an error.
$ErrorActionPreference = 'Continue'
$ProgressPreference = 'SilentlyContinue'
# $PSScriptRoot is empty inside the param() block when run with -File, so resolve the root here.
if (-not $Root) { $Root = Split-Path -Parent $MyInvocation.MyCommand.Path | Split-Path -Parent }
$Root = [IO.Path]::GetFullPath($Root).TrimEnd('\', '/')
$script:Step = 0
# -OutDir: put new projects (and their video) here instead of <root>\projects (useful for tests and Drive folders).
if (-not $OutDir) { $OutDir = Join-Path $Root 'projects' }
$OutDir = [IO.Path]::GetFullPath($OutDir).TrimEnd('\', '/')

function Say([string]$Text, [string]$Color = 'White') { Write-Host "[voxel] $Text" -ForegroundColor $Color }
function Step([string]$Text) { $script:Step++; Write-Host ''; Write-Host ("[{0}] {1}" -f $script:Step, $Text) -ForegroundColor Cyan }
function Fail([string]$Text) { Write-Host "[voxel] ERROR: $Text" -ForegroundColor Red; exit 1 }

function Need-Tool([string]$Exe, [string]$Hint) {
  if (-not (Get-Command $Exe -ErrorAction SilentlyContinue)) { Fail "'$Exe' not found. $Hint" }
}

# Run a native program on a file path, stream its output to the screen and $LogPath, fail on a non-zero exit.
function Invoke-Logged([string]$Exe, [string[]]$Arguments, [string]$What, [string]$LogPath) {
  $cmd = "$Exe " + (($Arguments | ForEach-Object { if ($_ -match '[\s"]') { '"' + ($_ -replace '"', '\"') + '"' } else { $_ } }) -join ' ')
  Say ("{0}: {1}" -f $What, $cmd) 'DarkGray'
  # Write-Host (not bare strings): output must never leak into the caller's return value.
  & $Exe @Arguments 2>&1 | ForEach-Object {
    $line = "$_".TrimEnd()
    # HyperFrames 0.10 prints a harmless StaticGuard complaint about window.__timelines; the templates
    # are canvas films driven by hf-seek events, so hide only that line.
    if ($line -match '^\[StaticGuard\] Invalid HyperFrame contract') { return }
    Write-Host $line
    [IO.File]::AppendAllText($LogPath, $line + "`r`n", [Text.Encoding]::UTF8)
  }
  if ($LASTEXITCODE -ne 0) { Fail "$What failed (exit code $LASTEXITCODE). Log: $LogPath" }
}

# UTF-8 file read/write without BOM: Windows PowerShell 5.1 reads BOM-less files as ANSI, which
# breaks Hindi / Devanagari text in film.js (city template) and adds a BOM back on Set-Content.
function Read-Utf8([string]$Path) { return [IO.File]::ReadAllText($Path, [Text.Encoding]::UTF8) }
function Write-Utf8([string]$Path, [string]$Text) {
  try { [IO.File]::WriteAllText($Path, $Text, (New-Object System.Text.UTF8Encoding($false))) }
  catch { Fail "Could not write '$Path'. $_" }
}

function Get-MediaSeconds([string]$Path) {
  Need-Tool 'ffprobe' 'Install FFmpeg (it includes ffprobe): winget install Gyan.FFmpeg'
  $out = & ffprobe -v error -show_entries format=duration -of default=noprint_wrappers=1:nokey=1 $Path
  if ($LASTEXITCODE -ne 0 -or -not $out) { Fail "ffprobe could not read '$Path'." }
  return [double]::Parse(("$out" -split "`n")[0].Trim(), [Globalization.CultureInfo]::InvariantCulture)
}

function Get-CompositionSeconds([string]$Project) {
  $index = Join-Path $Project 'index.html'
  $duration = [regex]::Match((Read-Utf8 $index), 'data-duration="([0-9.]+)"')
  if (-not $duration.Success) { Fail "No data-duration in $index" }
  return [double]::Parse($duration.Groups[1].Value, [Globalization.CultureInfo]::InvariantCulture)
}

# Resolve a project folder (never a template itself unless that is literally what was asked for).
function Resolve-Project([string]$Project) {
  if (-not $Project) { Fail "Tell me the project name, e.g. -Name my-song (or use 'new')." }
  $p = if ([IO.Path]::IsPathRooted($Project)) { $Project } else { Join-Path $OutDir $Project }
  $p = [IO.Path]::GetFullPath($p).TrimEnd('\', '/')
  if (-not (Test-Path -LiteralPath (Join-Path $p 'index.html'))) { Fail "No index.html in '$p'. Create it first with: scripts\render.ps1 new -Name $Project -Song <song.mp3>" }
  if ($p -match ('^' + [regex]::Escape((Join-Path $Root 'templates')) + '\\')) { Say "WARNING: you are working on a template, not a project. Use 'new' to make your own copy." 'Yellow' }
  return $p
}

# Copy template, add the song, set the duration in index.html and film.js.
function Invoke-New([string]$Project, [string]$SongPath, [string]$Which, [double]$Wanted) {
  Step "New project '$Project' from templates\$Which"
  if (-not $Project) { Fail "Give a project name: -Name my-song" }
  $tpl = Join-Path $Root "templates\$Which"
  if (-not (Test-Path -LiteralPath (Join-Path $tpl 'index.html'))) { Fail "Template not found: $tpl" }
  $proj = if ([IO.Path]::IsPathRooted($Project)) { $Project } else { Join-Path $OutDir $Project }
  $proj = [IO.Path]::GetFullPath($proj).TrimEnd('\', '/')
  if (Test-Path -LiteralPath (Join-Path $proj 'index.html')) { Fail "'$proj' already has an index.html. Pick another -Name or edit it in place." }
  if (-not $SongPath) { Fail "Give the song: -Song <path to mp3/wav>" }
  if (-not (Test-Path -LiteralPath $SongPath -PathType Leaf)) { Fail "Song not found: $SongPath" }
  $SongPath = (Resolve-Path -LiteralPath $SongPath).Path

  $html = Read-Utf8 (Join-Path $tpl 'index.html')
  $old = [regex]::Match($html, 'data-duration="([0-9.]+)"')
  if (-not $old.Success) { Fail "No data-duration in $tpl\index.html" }
  $oldDur = $old.Groups[1].Value
  $songSec = Get-MediaSeconds $SongPath
  Say ("Song length: {0:0.00} s (template was {1})" -f $songSec, $oldDur)
  $newDur = if ($Wanted -gt 0) { $Wanted } else { [Math]::Floor($songSec * 30) / 30 }
  if ($Wanted -le 0 -and $newDur -lt 1) { Fail "Song is too short. Use -Duration to set the composition length explicitly." }
  if ($newDur -gt 75) { Say "WARNING: compositions longer than ~75 s render slowly." 'Yellow' }
  $isMp3 = [IO.Path]::GetExtension($SongPath) -eq '.mp3'
  if (-not $isMp3) { Need-Tool 'ffmpeg' 'Install FFmpeg to convert the input audio to MP3.' }

  New-Item -ItemType Directory -Force -Path $proj -ErrorAction Stop | Out-Null
  $audioDir = Join-Path $proj 'assets'
  New-Item -ItemType Directory -Force -Path $audioDir -ErrorAction Stop | Out-Null
  $audioPath = Join-Path $audioDir 'song.mp3'
  if ($isMp3) {
    Copy-Item -LiteralPath $SongPath -Destination $audioPath -Force -ErrorAction Stop
  } else {
    & ffmpeg -v error -y -i $SongPath -map 0:a:0 -c:a libmp3lame -q:a 2 $audioPath
    if ($LASTEXITCODE -ne 0) { Fail "Could not convert '$SongPath' to MP3." }
  }
  Get-ChildItem -LiteralPath $tpl | Where-Object { $_.Name -notin @('assets', 'index.html') } |
    Copy-Item -Destination $proj -Recurse -Force -ErrorAction Stop
  Get-ChildItem -LiteralPath (Join-Path $tpl 'assets') | Where-Object Name -ne 'song.mp3' |
    Copy-Item -Destination $audioDir -Recurse -Force -ErrorAction Stop
  $durText = $newDur.ToString('0.###', [Globalization.CultureInfo]::InvariantCulture)
  $html = $html -replace 'data-duration="[0-9.]+"', ('data-duration="{0}"' -f $durText)

  # film.js: the two end times (sky template: "(SC[i+1]||{a:74.4}).a" and a "cl(T+...,0,74.4)" clamp)
  # plus an optional per-scene end "e" (e.g. {a:69.2,e:71.3,m:'rose'}) for shorter songs.
  $film = Join-Path $proj 'film.js'
  if (Test-Path -LiteralPath $film) {
    $js = Read-Utf8 $film
    $before = $js
    $esc = [regex]::Escape($oldDur)
    $js = $js -replace ('(\bcl\(T\+[^,\r\n]+,0,)' + $esc + '\)'), ('${1}' + $durText + ')')
    # End the sky camera move at the earlier of the scene's optional end key and the composition cutoff.
    $oldCam = 'const i=at(t),s=SC[i],e=(SC[i+1]||{a:' + $oldDur + '}).a,u=t-s.a,n=cl(u/(e-s.a)),'
    $newCam = ('const i=at(t),s=SC[i],e=SC[i+1]?.a??{0},stop=Math.min(e,s.e??Infinity,{0}),u=cl(t-s.a,0,Math.max(0,stop-s.a)),n=cl(u/Math.max(1e-6,stop-s.a)),' -f $durText)
    $js = $js.Replace($oldCam, $newCam)
    if ($Which -eq 'sky') { $js = $js.Replace('if(i<18&&e-t<.24)', ('if(i<18&&e<{0}&&e-t<.24)' -f $durText)) }
    if ($js -ne $before) { Write-Utf8 $film $js; Say "film.js: end times -> $durText" }
    if ($js -notmatch ('cl\(T\+[^,\r\n]+,0,' + [regex]::Escape($durText) + '\)')) {
      Say "WARNING: check the end-time clamp in film.js." 'Yellow'
    }
  } else { Say "film.js not found; skipped end-time fix." 'Yellow' }

  Write-Utf8 (Join-Path $proj 'index.html') $html
  Say "index.html: data-duration -> $durText (both places)"
  Say "Project ready: $proj" 'Green'
  Say "Next: write your scenes/words in film.js, then: scripts\render.ps1 stills -Name $Project" 'Green'
  return $proj
}

function Get-SceneTimes([string]$Proj) {
  $film = Join-Path $Proj 'film.js'
  if (-not (Test-Path -LiteralPath $film)) { Fail "No film.js in $Proj" }
  $text = Read-Utf8 $film
  $duration = Get-CompositionSeconds $Proj
  $sky = [regex]::Match($text, '(?s)const SC\s*=\s*\[(.*?)\]\s*;\s*const at\b')
  if ($sky.Success) {
    $scenes = [regex]::Matches($sky.Groups[1].Value, '\{\s*a:\s*([0-9.]+)\s*,\s*(?:e:\s*([0-9.]+)\s*,\s*)?m:')
    for ($i = 0; $i -lt $scenes.Count; $i++) {
      $start = [double]$scenes[$i].Groups[1].Value
      if ($start -ge $duration) { break }
      $end = $duration
      if ($i + 1 -lt $scenes.Count) { $end = [Math]::Min($end, [double]$scenes[$i + 1].Groups[1].Value) }
      $ownEnd = $scenes[$i].Groups[2]
      if ($ownEnd.Success -and [double]$ownEnd.Value -gt $start) { $end = [Math]::Min($end, [double]$ownEnd.Value) }
      [pscustomobject]@{ N = $i; Start = $start; End = $end; Mid = ($start + $end) / 2 }
    }
    return
  }

  $city = [regex]::Match($text, '(?s)const SHOTS\s*=\s*\[(.*?)\]\s*;\s*function camAt\b')
  if ($city.Success) {
    $shots = [regex]::Matches($city.Groups[1].Value, '(?:drift\(\s*|\{\s*a:\s*)([0-9.]+)\s*,\s*(?:b:\s*)?([0-9.]+)')
    for ($i = 0; $i -lt $shots.Count; $i++) {
      $start = [double]$shots[$i].Groups[1].Value
      if ($start -ge $duration) { break }
      $end = [Math]::Min($duration, [double]$shots[$i].Groups[2].Value)
      [pscustomobject]@{ N = $i; Start = $start; End = $end; Mid = ($start + $end) / 2 }
    }
  }
}

function Invoke-List([string]$Project) {
  $proj = Resolve-Project $Project
  $sc = @(Get-SceneTimes $proj)
  if (-not $sc.Count) { Say "No scenes found in film.js." 'Yellow'; return }
  foreach ($s in $sc) { Write-Host ("scene {0,2}  {1,6:0.00}s -> {2,6:0.00}s   mid {3,6:0.00}s" -f $s.N, $s.Start, $s.End, $s.Mid) }
  Say ("{0} scenes. Use: scripts\render.ps1 stills -Name {1} -Times ""{2}""" -f $sc.Count, $Project, (Format-At @($sc | ForEach-Object { $_.Mid }))) 'Green'
}

# npx hyperframes snapshot -> PNGs in $OutDir; returns the list of PNG paths in order.
function Invoke-Snapshot([string]$Proj, [string]$At, [string]$OutDir) {
  if (Test-Path -LiteralPath $OutDir) { Remove-Item -LiteralPath $OutDir -Recurse -Force }
  New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
  $snapLog = "$OutDir.log"
  Set-Content -LiteralPath $snapLog -Value '' -Encoding UTF8
  $hfArgs = @('--yes', 'hyperframes', 'snapshot', $Proj, '--no-end', '--at', $At, '-o', $OutDir, '--timeout', '170000')
  # Use a single browser run so HyperFrames does not leave a warm process behind after automation.
  $oldWarmCheck = $env:HYPERFRAMES_NO_WARM_CHECK
  $env:HYPERFRAMES_NO_WARM_CHECK = '1'
  try {
    Invoke-Logged 'npx' $hfArgs 'hyperframes snapshot' $snapLog
  }
  finally {
    $env:HYPERFRAMES_NO_WARM_CHECK = $oldWarmCheck
  }
  $pngs = @(Get-ChildItem -LiteralPath $OutDir -Filter 'frame-*.png' | Sort-Object Name | ForEach-Object { $_.FullName })
  if (-not $pngs.Count) { Fail "snapshot produced no PNGs (log: $snapLog)." }
  return $pngs
}

# Tile PNGs into one contact sheet with ffmpeg (works on Windows; no shell glob needed).
function New-Sheet([string[]]$Pngs, [string]$OutJpg, [int]$Width, [int]$Cols) {
  # ffmpeg's tile filter stacks one input stream, so build one concat list from the PNGs
  $tmp = Join-Path ([IO.Path]::GetTempPath()) ("voxel-sheet-" + [guid]::NewGuid().ToString('N'))
  New-Item -ItemType Directory -Force -Path $tmp | Out-Null
  try {
    $sheetList = Join-Path $tmp 'list.txt'
    $sheetLines = @($Pngs | ForEach-Object { "file '" + $_.Replace('\', '/').Replace("'", "'\''") + "'" })
    Write-Utf8 $sheetList (($sheetLines -join "`n") + "`n")
    $rows = [Math]::Ceiling($Pngs.Count / [double]$Cols)
    $argList = @('-v', 'error', '-y', '-f', 'concat', '-safe', '0', '-i', $sheetList,
      '-vf', ("scale={0}:-2:flags=lanczos,tile={1}x{2}:padding=4:margin=4:color=white" -f $Width, $Cols, $rows), '-frames:v', '1', '-update', '1', '-q:v', '3', $OutJpg)
    $sheetLog = Join-Path $tmp 'sheet.log'
    Set-Content -LiteralPath $sheetLog -Value '' -Encoding UTF8
    Invoke-Logged 'ffmpeg' $argList 'ffmpeg contact sheet' $sheetLog
    if (-not (Test-Path -LiteralPath $OutJpg)) { Fail "ffmpeg could not build $OutJpg (log: $sheetLog)" }
  }
  finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
}

function Format-At([double[]]$T) { return (($T | ForEach-Object { $_.ToString('0.###', [Globalization.CultureInfo]::InvariantCulture) }) -join ',') }

function Invoke-Stills([string]$Project, [string]$UseTimes) {
  $proj = Resolve-Project $Project
  Step "Storyboard stills for $(Split-Path $proj -Leaf)"
  $at = $UseTimes
  if ($at -eq 'seconds') {
    $dur = Get-CompositionSeconds $proj
    $at = Format-At @(1..([Math]::Ceiling($dur)) | Where-Object { $_ -lt $dur })
    if (-not $at) { $at = '0' }
  }
  elseif (-not $at) {
    $sc = @(Get-SceneTimes $proj)
    if (-not $sc.Count) { Fail "No scenes found in film.js; pass -Times ""1.5,4,9.2""." }
    $at = Format-At @($sc | ForEach-Object { $_.Mid }); Say ("Using one still per scene ({0} scenes)." -f $sc.Count)
  }
  $out = Join-Path $proj 'stills_storyboard'
  Copy-Item -LiteralPath (Join-Path $proj 'film.js') -Destination (Join-Path $proj 'film.js.bak') -Force
  $pngs = Invoke-Snapshot $proj $at $out
  $jpg = Join-Path $proj 'storyboard.jpg'
  New-Sheet $pngs $jpg $TileWidth $Columns
  Say ("{0} stills -> {1}" -f $pngs.Count, $jpg) 'Green'
  Say "Look at every still, fix what is cropped/hidden/unreadable, then send the storyboard and WAIT for approval before rendering." 'Yellow'
  return $jpg
}

function Invoke-Check([string]$Project) {
  $proj = Resolve-Project $Project
  Step "One still per second for $(Split-Path $proj -Leaf)"
  $dur = Get-CompositionSeconds $proj
  $at = Format-At @(0..([Math]::Ceiling($dur) - 1) | ForEach-Object { [double]$_ + 0.5 } | Where-Object { $_ -lt $dur })
  if (-not $at) { $at = Format-At ($dur / 2) }
  $out = Join-Path $proj 'stills_check'
  Copy-Item -LiteralPath (Join-Path $proj 'film.js') -Destination (Join-Path $proj 'film.js.bak') -Force
  $pngs = Invoke-Snapshot $proj $at $out
  $jpg = Join-Path $proj 'check.jpg'
  New-Sheet $pngs $jpg $TileWidth $Columns
  Say ("{0} stills -> {1}" -f $pngs.Count, $jpg) 'Green'
  Say "Fix what is cropped, hidden or unreadable, then run render." 'Yellow'
  return $jpg
}

# Verify the rendered mp4 against the song: length, size, audio, black frames. Make the small share copy.
function Test-Rendered([string]$Project, [string]$Video, [double]$WantDur) {
  Step "Verify $(Split-Path $Video -Leaf)"
  $song = Join-Path $Project 'assets\song.mp3'
  $vDur = Get-MediaSeconds $Video
  $sDur = if (Test-Path -LiteralPath $song) { Get-MediaSeconds $song } else { 0 }
  $vStream = & ffprobe -v error -select_streams v:0 -show_entries stream=width,height,r_frame_rate -of csv=p=0 $Video
  $aStream = & ffprobe -v error -select_streams a:0 -show_entries stream=codec_name -of csv=p=0 $Video
  $size = (Get-Item -LiteralPath $Video).Length
  $ok = $true
  Write-Host ("  video   : {0}  ({1:0.00} s, {2:0.0} MB)" -f $vStream, $vDur, ($size / 1MB))
  Write-Host ("  audio   : {0}" -f ($(if ($aStream) { "$aStream" -replace '\s+$', '' } else { 'NONE' })))
  Write-Host ("  song    : {0:0.00} s" -f $sDur)
  if (-not $vStream) { Say "  FAIL: no video stream." 'Red'; $ok = $false }
  if (-not $aStream) { Say "  FAIL: no audio stream." 'Red'; $ok = $false }
  if ([Math]::Abs($vDur - $WantDur) -gt 0.5) {
    Say ("  FAIL: video is {0:0.00}s, expected {1:0.00}s." -f $vDur, $WantDur) 'Red'
    $ok = $false
  }

  # audio levels of the video vs the song (mean / max volume)
  $va = if ($aStream) { & ffmpeg -hide_banner -nostats -i $Video -map 0:a:0 -af volumedetect -f null NUL 2>&1 | Out-String } else { '' }
  $sa = if ($sDur -gt 0) { & ffmpeg -hide_banner -nostats -i $song -map 0:a:0 -t (Format-At $WantDur) -af volumedetect -f null NUL 2>&1 | Out-String } else { '' }
  $mv = @([regex]::Matches($va, 'mean_volume:\s*(-?[0-9.]+)') | ForEach-Object { $_.Groups[1].Value })
  $xv = @([regex]::Matches($va, 'max_volume:\s*(-?[0-9.]+)') | ForEach-Object { $_.Groups[1].Value })
  $meanV = if ($mv.Count) { $mv[-1] } else { '' }
  $maxV = if ($xv.Count) { $xv[$xv.Count - 1] } else { '' }
  $meanS = [regex]::Match($sa, 'mean_volume:\s*(-?[0-9.]+)').Groups[1].Value
  Write-Host ("  volume  : video mean {0} dB / max {1} dB; song mean {2} dB" -f $meanV, $maxV, $meanS)
  if ($aStream -and (-not $meanV -or [double]$meanV -lt -55)) { Say "  FAIL: the audio level is missing or almost silent." 'Red'; $ok = $false }
  elseif ($meanS -and [Math]::Abs([double]$meanV - [double]$meanS) -gt 6) { Say "  WARN: video audio is >6 dB off the song (check the mix)." 'Yellow' }

  # black frames (blackdetect on a downscaled copy keeps it fast)
  $bd = & ffmpeg -hide_banner -nostats -i $Video -vf "scale=216:-2,blackdetect=d=0.25:pix_th=0.06" -an -f null NUL 2>&1 | Out-String
  $black = @([regex]::Matches($bd, 'black_start:\s*([0-9.]+)\s+black_end:\s*([0-9.]+)') | ForEach-Object { "{0:0.0}-{1:0.0}s" -f [double]$_.Groups[1].Value, [double]$_.Groups[2].Value })
  if ($black.Count) { Say ("  WARN: black frames at {0} (a blank white page in stills = script error)." -f ($black -join ', ')) 'Yellow' }
  else { Write-Host "  black   : none" }
  if (-not $ok) { Fail "The render has problems (see FAIL lines above)." }

  Step "Small copy for sharing (crf 24)"
  $share = [IO.Path]::ChangeExtension($Video, $null).TrimEnd('.') + '_share.mp4'
  $logShare = Join-Path $Project 'share-copy.log'
  Set-Content -LiteralPath $logShare -Value '' -Encoding UTF8
  Invoke-Logged 'ffmpeg' @('-v', 'error', '-y', '-i', $Video, '-c:v', 'libx264', '-preset', 'veryfast', '-crf', '24', '-c:a', 'aac', '-b:a', '128k', '-movflags', '+faststart', $share) 'ffmpeg share copy' $logShare
  Say ("{0} ({1:0.0} MB)" -f $share, ((Get-Item -LiteralPath $share).Length / 1MB)) 'Green'
  return $share
}

function Invoke-Render([string]$Project, [switch]$Forced, [switch]$Confirmed) {
  $proj = Resolve-Project $Project
  Step "Render $(Split-Path $proj -Leaf)"
  $sb = Join-Path $proj 'storyboard.jpg'
  if (-not (Test-Path -LiteralPath $sb)) { Say "No storyboard.jpg yet. Run 'stills' and show the storyboard first." 'Yellow' }
  $bak = Join-Path $proj 'film.js.bak'
  if ((Test-Path -LiteralPath $bak) -and (Test-Path -LiteralPath (Join-Path $proj 'film.js'))) {
    $same = (Get-FileHash -LiteralPath $bak -Algorithm MD5).Hash -eq (Get-FileHash -LiteralPath (Join-Path $proj 'film.js') -Algorithm MD5).Hash
    if (-not $same -and -not $Forced -and -not $Confirmed) { Say "film.js changed since the last stills: look at fresh stills (or check) before rendering." 'Yellow' }
  }
  if (-not $Forced -and -not $Confirmed) {
    Fail "Rendering needs the storyboard approved. Re-run with -Force (or -Yes) once the person said yes. Do not render before that."
  }
  Need-Tool 'ffmpeg' 'Install FFmpeg: winget install Gyan.FFmpeg'
  Need-Tool 'ffprobe' 'Install FFmpeg (includes ffprobe): winget install Gyan.FFmpeg'
  $video = Join-Path (Split-Path $proj -Parent) ((Split-Path $proj -Leaf) + '.mp4')
  $logR = Join-Path $proj 'render.log'
  # the mp4 duration must match the composition's data-duration (index.html), not the raw mp3
  $wantDur = Get-CompositionSeconds $proj
  Set-Content -LiteralPath $logR -Value '' -Encoding UTF8
  # These canvas films are heavy (10 jittered sub-frames per frame, 1080x1920): a single seek can keep the
  # page busy for well over HyperFrames' default 45 s capture-calibration window, which fails with
  # CAPTURE_PAGE_BUSY even though stills render fine. Give the page up to 4 minutes per answer.
  $oldBusy = $env:PRODUCER_PAGE_UNRESPONSIVE_TIMEOUT_MS
  $env:PRODUCER_PAGE_UNRESPONSIVE_TIMEOUT_MS = '240000'
  Push-Location -LiteralPath $proj
  try {
    Invoke-Logged 'npx' @('--yes', 'hyperframes', 'render', '--fps', '30', '--quality', 'high', '-o', $video) 'hyperframes render' $logR
  }
  finally { Pop-Location; $env:PRODUCER_PAGE_UNRESPONSIVE_TIMEOUT_MS = $oldBusy }
  if (-not (Test-Path -LiteralPath $video)) { Fail "Render finished but '$video' was not written." }
  $share = Test-Rendered $proj $video $wantDur
  Say ("Done. Video: {0}   Share copy: {1}" -f $video, $share) 'Green'
  return $video
}

# ---------------- dispatch ----------------
Say "voxel-song-video automation (root: $Root)"
switch ($Command) {
  'new'    { [void](Invoke-New $Name $Song $Template $Duration) }
  'list'   { Invoke-List $Name }
  'stills' { [void](Invoke-Stills $Name $Times) }
  'check'  { [void](Invoke-Check $Name) }
  'render' { [void](Invoke-Render $Name -Forced:$Force -Confirmed:$Yes) }
  'flow'   {
    $p = Invoke-New $Name $Song $Template $Duration
    [void](Invoke-Stills $p $Times)
    Say "Storyboard is in storyboard.jpg. Show it, wait for approval, then render." 'Yellow'
  }
  'all'    {
    $p = Invoke-New $Name $Song $Template $Duration
    [void](Invoke-Stills $p $Times)
    [void](Invoke-Check $p)
    [void](Invoke-Render $p -Forced:$Force -Confirmed:$Yes)
  }
}
