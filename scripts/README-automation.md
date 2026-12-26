# Voxel song video: automation

Ye skill ke manual steps (SKILL.md) ko ek command mein kar deta hai. Windows PowerShell ke liye hai.

## Ek baar setup

1. Node.js 22+, FFmpeg (ffprobe ke saath) aur Claude Code pehle se installed hone chahiye.
2. Timing ke liye Python 3.10-3.12 chahiye. Pehli baar `timing.ps1` khud ek chhota venv bana lega (`.venv-timing`), usmein demucs aur faster-whisper install karega. Ek hi baar.

## Commands

Sab commands repo folder se chalao:

| Kaam                                               | Command                                                                                                                 |
| -------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------- |
| Naya project banao (song daalo, duration set karo) | `powershell -NoProfile -ExecutionPolicy Bypass -File scripts\render.ps1 new -Name my-song -Song "C:\songs\my song.mp3"` |
| Scene list dekho (scene number, time)              | `... scripts\render.ps1 list -Name my-song`                                                                             |
| Har scene ki ek still + storyboard.jpg             | `... scripts\render.ps1 stills -Name my-song`                                                                           |
| Har second ki still + check.jpg                    | `... scripts\render.ps1 check -Name my-song`                                                                            |
| Render + check + chhoti copy                       | `... scripts\render.ps1 render -Name my-song -Force`                                                                    |
| Words ka time nikaalo                              | `powershell -NoProfile -ExecutionPolicy Bypass -File scripts\timing.ps1 -Song "C:\songs\my song.mp3" -Lang hi`          |
| City template se naya project                      | `... scripts\render.ps1 new -Name my-song -Song "..." -Template city`                                                   |

`flow` = `new` + `stills`. `all` = `new` + `stills` + `check` + `render` (phir bhi `-Force` chahiye).

## Kya kya automatic hai

- **new**: `templates\sky` ya `templates\city` ko `projects\<name>` mein copy karta hai, song ko `assets\song.mp3` bana deta hai, `index.html` mein dono `data-duration` set karta hai (song ki length, 30 fps ke frame par), aur `film.js` mein end time badal deta hai. Sky template mein scene 13 ka drift bhi song ke khatam hone par ruk jata hai.
- **stills**: `film.js` se har scene ka beech ka time nikaalta hai, `npx hyperframes snapshot` se PNG banata hai, ffmpeg se ek `storyboard.jpg` contact sheet banata hai. `film.js` ka backup `film.js.bak` mein rakhta hai.
- **check**: song ke har second ka ek still (0.5s, 1.5s, ...) aur `check.jpg`.
- **render**: `npx hyperframes render --fps 30 --quality high -o ..\<name>.mp4`, phir ffprobe se length / audio / size, ffmpeg se awaaz ka level aur black frames, phir `-crf 24` wali `<name>_share.mp4`.
- **timing**: `scripts\transcribe.py` ko private venv mein chalata hai, output `timing\<song>\words.txt` mein save karta hai.

## Zaroori baatein

- **Render se pehle storyboard dikhana zaroori hai.** `render` bina `-Force` (ya `-Yes`) ke saaf mana kar deta hai. Storyboard pasand aane ke baad hi `-Force` lagao.
- Song lamba ho (75s se zyada) to `new` warning deta hai. 30-75 second ka hissa sabse achha rehta hai.
- Chhote song (jaise 30-45s) mein aakhri scene ke paas waqt kam pad sakta hai. `stills` batata hai kaunsa scene chhota hai. Us scene ki SC entry mein `e:<khatam hone ka time>` add kar do, e.g. `{a:20,m:'rose',e:23,...}`.
- Kuch text galat ya blank dikhe to `stills\<...>.log` dekho; blank safed frame ka matlab aksar script error hota hai.
- `-OutDir "D:\Song Video"` dekar projects kahin aur bhi rakh sakte ho (default `<root>\projects`).
- Har project ke andar `stills_storyboard\`, `stills_check\`, `*.log` bante hain; unhe delete kar sakte ho.

## Purane commands (manual)

`scripts\stills.sh` (Mac/bash) aur `scripts\transcribe.py` waise hi hain jaise SKILL.md mein likhe hain; upar wale scripts unhi ke upar bane hain.
