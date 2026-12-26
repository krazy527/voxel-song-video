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

# Run a native program on a file path, stream its output to the screen and $Log, fail on a non-zero exit.
function Invoke-Logged([string]$Exe, [string[]]$Arguments, [string]$What, [string]$Log) {
  $cmd = "$Exe " + (($Arguments | ForEach-Object { if ($_ -match '[\s"]') { '"' + ($_ -replace '"', '\"') + '"' } else { $_ } }) -join ' ')
  Say ("{0}: {1}" -f $What, $cmd) 'DarkGray'
  & $Exe @Arguments 2>&1 | ForEach-Object { "$_".TrimEnd(); [IO.File]::AppendAllText($Log, "$($_.ToString().TrimEnd())`r`n", [Text.Encoding]::UTF8) }
  if ($LASTEXITCODE -ne 0) { Fail "$What failed (exit code $LASTEXITCODE). Log: $Log" }
}

function Get-MediaSeconds([string]$Path) {
  Need-Tool 'ffprobe' 'Install FFmpeg (it includes ffprobe): winget install Gyan.FFmpeg'
  $out = & ffprobe -v error -show_entries format=duration -of default=noprint_wrappers=1:nokey=1 $Path
  if ($LASTEXITCODE -ne 0 -or -not $out) { Fail "ffprobe could not read '$Path'." }
  return [double]::Parse(("$out" -split "`n")[0].Trim(), [Globalization.CultureInfo]::InvariantCulture)
}

# Scene start times from templates/sky/film.js (the SC array).
function Get-SkyScenes([string]$FilmJs) {
  $text = Get-Content -LiteralPath $FilmJs -Raw
  # the sky template writes "const SC=[{a:0,m:'violet'"); the city template uses other arrays and is handled in Get-SceneTimes
  $i = $text.IndexOf('const SC=['); if ($i -lt 0) { return @() }
  if ($text.Substring($i, 40) -notmatch '^const SC=\[\s*(?:0,\s*)?\{') { return @() }
  $j = $text.IndexOf('const at=', $i); if ($j -lt 0) { return @() }
  $re = [regex]'\{a:([0-9.]+)(?:,e:[0-9.]+)?,m:'
  $ms = $re.Matches($text.Substring($i, $j - $i))
  $t = @(); foreach ($m in $ms) { $t += [double]::Parse($m.Groups[1].Value, [Globalization.CultureInfo]::InvariantCulture) }
  return , $t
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
  if (-not (Test-Path -LiteralPath $SongPath)) { Fail "Song not found: $SongPath" }
  $SongPath = (Resolve-Path -LiteralPath $SongPath).Path

  New-Item -ItemType Directory -Force -Path $proj | Out-Null
  Copy-Item -Path (Join-Path $tpl '*') -Destination $proj -Recurse -Force
  Copy-Item -LiteralPath $SongPath -Destination (Join-Path $proj 'assets\song.mp3') -Force
  Say "Copied template + song to $proj"

  $index = Join-Path $proj 'index.html'
  $html = Get-Content -LiteralPath $index -Raw
  $old = [regex]::Match($html, 'data-duration="([0-9.]+)"')
  if (-not $old.Success) { Fail "No data-duration in $index" }
  $oldDur = $old.Groups[1].Value
  $newDur = $Wanted
  if (-not $newDur -or $newDur -le 0) {
    $songSec = Get-MediaSeconds (Join-Path $proj 'assets\song.mp3')
    Say ("Song length: {0:0.00} s (template was {1})" -f $songSec, $oldDur)
    if ($songSec -gt 75) { Say "WARNING: songs longer than ~75 s render slowly and the skill suggests a 30-75 s part." 'Yellow' }
    $newDur = [Math]::Floor($songSec * 30) / 30          # whole frames at 30 fps, never longer than the song
    if ($newDur -lt 1) { Fail "Song is too short." }
  }
  $durText = $newDur.ToString('0.###', [Globalization.CultureInfo]::InvariantCulture)
  $html = $html -replace 'data-duration="[0-9.]+"', ('data-duration="{0}"' -f $durText)
  Set-Content -LiteralPath $index -Value $html -Encoding UTF8 -NoNewline
  Say "index.html: data-duration -> $durText (both places)"

  # film.js: the two end times (sky template: "(SC[i+1]||{a:74.4}).a" and a "cl(T+...,0,74.4)" clamp)
  # plus an optional per-scene end "e" (e.g. {a:69.2,e:71.3,m:'rose'}) for shorter songs.
  $film = Join-Path $proj 'film.js'
  if (Test-Path -LiteralPath $film) {
    $js = Get-Content -LiteralPath $film -Raw
    $before = $js
    $esc = [regex]::Escape($oldDur)
    $js = $js -replace ('(\|\|\{a:)' + $esc + '(\}\)\.)a'), ('${1}' + $durText + '${2}a')
    $js = $js -replace (',0,' + $esc + '\)'), (',0,' + $durText + ')')
    # optional per-scene end key for shorter songs (add e:<end time> to an SC entry, e.g. {a:69.2,e:71.3,m:'rose'}):
    # past that key the camera simply holds the scene's final frame (the end of the song lands there).
    $oldCam = 'const i=at(t),s=SC[i],e=(SC[i+1]||{a:' + $durText + '}).a,u=t-s.a,n=cl(u/(e-s.a)),'
    $newCam = 'const i=at(t),s=SC[i],e=(SC[i+1]||{a:' + $durText + '}).a,u=Math.min(t-s.a,Math.max(0,((SC[i+1]||0,' + $durText + ').e??2e9)-s.a)),n=cl(u/(e-s.a)),'
    $js = $js.Replace($oldCam, $newCam)
    # the long drift of scene 13 must not run after the song ends
    $js = $js -replace '(i===13\?-3\*u)(:0;)', ('$1*Math.min(1,Math.max(0,({0}-t)/1.2))$2' -f $durText)
    if ($js -ne $before) { Set-Content -LiteralPath $film -Value $js -Encoding UTF8 -NoNewline; Say "film.js: end times -> $durText" }
    else { Say "film.js: no known end-time pattern found; edit the ends by hand." 'Yellow' }
    $hits = ([regex]::Matches($js, $esc)).Count
    if ($hits -gt 0) { Say "WARNING: film.js still mentions $oldDur in $hits place(s). Check them." 'Yellow' }
  } else { Say "film.js not found; skipped end-time fix." 'Yellow' }

  Say "Project ready: $proj" 'Green'
  Say "Next: write your scenes/words in film.js, then: scripts\render.ps1 stills -Name $Project" 'Green'
  return $proj
}

function Get-SceneTimes([string]$Proj) {
  $film = Join-Path $Proj 'film.js'
  if (-not (Test-Path -LiteralPath $film)) { Fail "No film.js in $Proj" }
  $text = Get-Content -LiteralPath $film -Raw
  # the sky template keeps its scene list in SC; the city template splits it over SHOTS/GK/BK/PH
  if ($text -match 'const SC=\[\{a:' -or $text -match 'const at=t=>\{let i=1;while\(i<SC\.length') {
    $ts = Get-SkyScenes $film
    $dur = if ($text -match 'cl\(T\+[^,]+,0,([0-9.]+)\)') { [double]::Parse($Matches[1], [Globalization.CultureInfo]::InvariantCulture) } else { 0 }
    $out = @()
    $ends = @([regex]::Matches($text.Substring($text.IndexOf('const SC=[')), '\{a:[0-9.]+(?:,e:([0-9.]+))?,m:') | ForEach-Object { if ($_.Groups[1].Success) { [double]::Parse($_.Groups[1].Value, [Globalization.CultureInfo]::InvariantCulture) } else { -1 } })
    for ($i = 0; $i -lt $ts.Count; $i++) {
      $a = $ts[$i]
      $isLast = ($i -eq $ts.Count - 1)
      $natural = if (-not $isLast) { $ts[$i + 1] } elseif ($dur -gt $a) { $dur } else { $a + 1.5 }
      $own = if ($i -lt $ends.Count) { $ends[$i] } else { -1 }
      if ($own -gt $a -and ($isLast -or $own -lt $natural)) { $natural = $own }
      $out += [pscustomobject]@{ N = $i; Start = $a; End = $natural; Mid = [Math]::Round(($a + $natural) / 2, 2); Last = $isLast }
    }
    return $out
  }
  elseif ($text -match 'const SHOTS=\[') {
    $i = $text.IndexOf('const SHOTS=['); $j = $text.IndexOf('function camAt', $i)
    $re = [regex]'drift\(\s*([0-9.]+)\s*,\s*([0-9.]+)|a:\s*([0-9.]+)\s*,\s*b:\s*([0-9.]+)'
    $out = @(); $n = 0
    foreach ($m in $re.Matches($text.Substring($i, $j - $i))) {
      $a = if ($m.Groups[1].Success) { $m.Groups[1].Value } else { $m.Groups[3].Value }
      $b = if ($m.Groups[2].Success) { $m.Groups[2].Value } else { $m.Groups[4].Value }
      $out += [pscustomobject]@{ N = $n; Start = [double]$a; End = [double]$b; Mid = [Math]::Round(([double]$a + [double]$b) / 2, 2) }; $n++
    }
    return $out
  }
  return @()
}

function Invoke-List([string]$Project) {
  $proj = Resolve-Project $Project
  $sc = Get-SceneTimes $proj
  if (-not $sc.Count) { Say "No scenes found in film.js." 'Yellow'; return }
  foreach ($s in $sc) { Write-Host ("scene {0,2}  {1,6:0.00}s -> {2,6:0.00}s   mid {3,6:0.00}s" -f $s.N, $s.Start, $s.End, $s.Mid) }
  Say ("{0} scenes. Use: scripts\render.ps1 stills -Name {1} -Times ""{2}""" -f $sc.Count, $Project, (($sc | ForEach-Object { $_.Mid }) -join ',')) 'Green'
}

# npx hyperframes snapshot -> PNGs in $OutDir; returns the list of PNG paths in order.
function Invoke-Snapshot([string]$Proj, [string]$At, [string]$OutDir) {
  if (Test-Path -LiteralPath $OutDir) { Remove-Item -LiteralPath $OutDir -Recurse -Force }
  New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
  $log = "$OutDir.log"
  Set-Content -LiteralPath $log -Value '' -Encoding UTF8
  $hfArgs = @('--yes', 'hyperframes', 'snapshot', $Proj, '--no-end', '--at', $At, '-o', $OutDir, '--timeout', '170000')
  Invoke-Logged 'npx' $hfArgs 'hyperframes snapshot' $log
  $pngs = @(Get-ChildItem -LiteralPath $OutDir -Filter 'frame-*.png' | Sort-Object Name | ForEach-Object { $_.FullName })
  if (-not $pngs.Count) { Fail "snapshot produced no PNGs (log: $log)." }
  return , $pngs
}

# Tile PNGs into one contact sheet with ffmpeg (works on Windows; no shell glob needed).
function New-Sheet([string[]]$Pngs, [string]$OutJpg, [int]$Width, [int]$Cols) {
  # ffmpeg's tile filter stacks one input stream, so build one concat list from the PNGs
  $tmp = Join-Path ([IO.Path]::GetTempPath()) ("voxel-sheet-" + [guid]::NewGuid().ToString('N'))
  New-Item -ItemType Directory -Force -Path $tmp | Out-Null
  try {
    $list = Join-Path $tmp 'list.txt'
    $lines = @($Pngs | ForEach-Object { "file '" + ($_ -replace '\\', '/' -replace "'", "'\\''") + "'" })
    [IO.File]::WriteAllText($list, ($lines -join "`n") + "`n", [Text.Encoding]::ASCII)   # no BOM: ffmpeg's concat demuxer trips on it
    Write-Host ("DEBUG list:[[" + ([IO.File]::ReadAllText($list)) + "]] count=$($Pngs.Count) first=$($Pngs[0])")
    $rows = [Math]::Ceiling($Pngs.Count / [double]$Cols)
    $argList = @('-v', 'error', '-y', '-f', 'concat', '-safe', '0', '-i', $list,
      '-vf', ("scale={0}:-2:flags=lanczos,tile={1}x{2}:padding=4:margin=4:color=white" -f $Width, $Cols, $rows), '-frames:v', '1', '-update', '1', '-q:v', '3', $OutJpg)
    $logF = Join-Path $tmp 'sheet.log'
    Set-Content -LiteralPath $logF -Value '' -Encoding UTF8
    Invoke-Logged 'ffmpeg' $argList 'ffmpeg contact sheet' $logF
    if (-not (Test-Path -LiteralPath $OutJpg)) { Write-Host ("list.txt was:`n" + (Get-Content -LiteralPath $list -Raw)); Fail "ffmpeg could not build $OutJpg" }
  }
  finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }
}

function Format-At([double[]]$T) { return (($T | ForEach-Object { $_.ToString('0.###', [Globalization.CultureInfo]::InvariantCulture) }) -join ',') }

function Invoke-Stills([string]$Project, [string]$UseTimes) {
  $proj = Resolve-Project $Project
  Step "Storyboard stills for $(Split-Path $proj -Leaf)"
  $at = $UseTimes
  if ($at -eq 'seconds') {
    $dur = Get-MediaSeconds (Join-Path $proj 'assets\song.mp3')
    $at = Format-At @(1..([Math]::Floor($dur)) | Where-Object { $_ -lt $dur })
  }
  elseif (-not $at) {
    $sc = Get-SceneTimes $proj
    if (-not $sc.Count) { Fail "No scenes found in film.js; pass -Times ""1.5,4,9.2""." }
    $at = Format-At @($sc | ForEach-Object { $_.Mid }); Say ("Using one still per scene ({0} scenes)." -f $sc.Count)
    $dropped = @($sc | Where-Object { $_.Last -and ($_.End - $_.Start) -lt 1.0 })
    if ($dropped.Count) {
      Say ("The song ends inside scene {0}, which the template gives only {1:0.00}s (too short to see). Fix it, e.g. shorten that scene: add e:<end time> to its SC entry in film.js." -f $dropped[0].N, ($dropped[0].End - $dropped[0].Start)) 'Yellow'
    }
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
  $dur = Get-MediaSeconds (Join-Path $proj 'assets\song.mp3')
  $at = Format-At @(0..([Math]::Floor($dur - 0.001)) | ForEach-Object { [double]$_ + 0.5 })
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
function Test-Rendered([string]$Project, [string]$Video) {
  Step "Verify $(Split-Path $Video -Leaf)"
  $song = Join-Path $Project 'assets\song.mp3'
  $vDur = Get-MediaSeconds $Video
  $sDur = if (Test-Path -LiteralPath $song) { Get-MediaSeconds $song } else { 0 }
  $vStream = & ffprobe -v error -select_streams v:0 -show_entries stream=width,height,r_frame_rate -of csv=p=0 $Video
  $aStream = & ffprobe -v error -select_streams a:0 -show_entries stream=codec_name -of csv=p=0 $Video
  $size = (Get-Item -LiteralPath $Video).Length
  $ok = $true
  Write-Host ("  video   : {0}  ({1}x, {2:0.0} MB)" -f ("$vStream" -replace '\s+$', ''), $vDur.ToString('0.00'), ($size / 1MB))
  Write-Host ("  audio   : {0}" -f ($(if ($aStream) { "$aStream" -replace '\s+$', '' } else { 'NONE' })))
  Write-Host ("  song    : {0:0.00} s" -f $sDur)
  if (-not $aStream) { Say "  FAIL: no audio stream." 'Red'; $ok = $false }
  if ($sDur -gt 0 -and [Math]::Abs($vDur - $sDur) -gt 0.5) { Say ("  WARN: video {0:0.00}s vs song {1:0.00}s (diff {2:0.00}s)" -f $vDur, $sDur, ($vDur - $sDur)) 'Yellow' }

  # audio levels of the video vs the song (mean / max volume)
  $va = & ffmpeg -hide_banner -nostats -i $Video -map 0:a:0 -af volumedetect -f null NUL 2>&1 | Out-String
  $sa = if ($sDur -gt 0) { & ffmpeg -hide_banner -nostats -i $song -af volumedetect -f null NUL 2>&1 | Out-String } else { '' }
  $meanV = [regex]::Match($va, 'mean_volume:\s*(-?[0-9.]+)').Groups[1].Value
  $maxV = [regex]::Match($va, 'max_volume:\s*(-?[0-9.]+)').Groups[1].Value
  $meanS = [regex]::Match($sa, 'mean_volume:\s*(-?[0-9.]+)').Groups[1].Value
  Write-Host ("  volume  : video mean {0} dB / max {1} dB; song mean {2} dB" -f $meanV, $maxV, $meanS)
  if ($meanV -and [double]$meanV -lt -55) { Say "  FAIL: the audio is (almost) silent." 'Red'; $ok = $false }
  elseif ($meanS -and [Math]::Abs([double]$meanV - [double]$meanS) -gt 6) { Say "  WARN: video audio is >6 dB off the song (check the mix)." 'Yellow' }

  # black frames (blackdetect on a downscaled copy keeps it fast)
  $bd = & ffmpeg -hide_banner -nostats -i $Video -vf "scale=216:-2,blackdetect=d=0.25:pix_th=0.06" -an -f null NUL 2>&1 | Out-String
  $black = @([regex]::Matches($bd, 'black_start:\s*([0-9.]+)\s+black_end:\s*([0-9.]+)') | ForEach-Object { "{0:0.0}-{1:0.0}s" -f [double]$_.Groups[1].Value, [double]$_.Groups[2].Value })
  if ($black.Count) { Say ("  WARN: black frames at {0} (a blank white page in stills = script error)." -f ($black -join ', ')) 'Yellow' }
  else { Write-Host "  black   : none" }

  Step "Small copy for sharing (crf 24)"
  $share = [IO.Path]::ChangeExtension($Video, $null).TrimEnd('.') + '_share.mp4'
  $logShare = Join-Path $Project 'share-copy.log'
  Set-Content -LiteralPath $logShare -Value '' -Encoding UTF8
  Invoke-Logged 'ffmpeg' @('-v', 'error', '-y', '-i', $Video, '-c:v', 'libx264', '-preset', 'veryfast', '-crf', '24', '-c:a', 'aac', '-b:a', '128k', '-movflags', '+faststart', $share) 'ffmpeg share copy' $logShare
  Say ("{0} ({1:0.0} MB)" -f $share, ((Get-Item -LiteralPath $share).Length / 1MB)) 'Green'
  if (-not $ok) { Fail "The render has problems (see FAIL lines above)." }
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
  Set-Content -LiteralPath $logR -Value '' -Encoding UTF8
  Push-Location -LiteralPath $proj
  try {
    Invoke-Logged 'npx' @('--yes', 'hyperframes', 'render', '--fps', '30', '--quality', 'high', '-o', $video) 'hyperframes render' $logR
  }
  finally { Pop-Location }
  if (-not (Test-Path -LiteralPath $video)) { Fail "Render finished but '$video' was not written." }
  $share = Test-Rendered $proj $video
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
    [void](Invoke-Stills $p $null)
    Say "Storyboard is in storyboard.jpg. Show it, wait for approval, then render." 'Yellow'
  }
  'all'    {
    $p = Invoke-New $Name $Song $Template $Duration
    [void](Invoke-Stills $p $null)
    [void](Invoke-Check $p)
    [void](Invoke-Render $p -Forced:$Force -Confirmed:$Yes)
  }
}
