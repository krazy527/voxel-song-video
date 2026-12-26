# Voxel song video automation

Ye skill ke manual steps (SKILL.md) ko ek command mein kar deta hai. Windows PowerShell ke liye hai.

## Ek baar setup

1. Node.js 22+ aur FFmpeg (ffprobe ke saath) install karo.
2. Timing ke liye Python 3.10-3.12 chahiye. Pehli baar `timing.ps1` `.venv-timing` banata hai aur Demucs aur faster-whisper install karta hai. Dependencies aur model files download karne ke liye internet chahiye.

## Commands

Repo folder se apne gaane ka path dekar storyboard banao.

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\render.ps1 flow -Name my-song -Song "C:\songs\my song.mp3"
```

`projects\my-song\film.js` mein apne gaane ke scenes aur word timings daalo. `stills` dobara chalao aur `storyboard.jpg` review karo. Approval ke baad `check` se frames dekho aur `render` chalao.

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\render.ps1 check -Name my-song
powershell -NoProfile -ExecutionPolicy Bypass -File scripts\render.ps1 render -Name my-song -Force
```

Dono MP4 files `projects\` mein milengi, `my-song.mp4` aur `my-song_share.mp4`.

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
`-OutDir "D:\Song Video"` dekar projects kahin aur bhi rakh sakte ho (default `<root>\projects`).

## Kya kya automatic hai

- **new** template copy karta hai, audio ko `assets\song.mp3` mein rakhta hai aur `index.html` aur `film.js` mein duration set karta hai. Default length song se aati hai aur 30 fps ke frame par set hoti hai. Apni length ke liye `-Duration 30` de sakte ho.
- **list**: `film.js` se scene number, shuru, khatam aur beech ka time print karta hai (sky aur city dono).
- **stills**: har scene ke beech ka time leta hai (`-Times "1.5,4,9.2"` se khud ke time bhi de sakte ho, `-Times seconds` se har second), `npx hyperframes snapshot` se PNG banata hai, ffmpeg se ek `storyboard.jpg` contact sheet banata hai. `film.js` ka backup `film.js.bak` mein rakhta hai.
- **check** film ke andar 0.5s, 1.5s, 2.5s jaise times par stills leta hai aur `check.jpg` banata hai.
- **render**: `npx hyperframes render --fps 30 --quality high -o ..\<name>.mp4`, phir ffprobe se length / audio / size, ffmpeg se awaaz ka level aur black frames, phir `-crf 24` wali `<name>_share.mp4`.
- **timing**: `scripts\transcribe.py` ko private venv mein chalata hai, output `timing\<song>\words.txt` mein save karta hai. `-Reinstall` se venv dobara ban jata hai.

## Zaroori baatein

- **Render se pehle storyboard dikhana zaroori hai.** `render` bina `-Force` (ya `-Yes`) ke saaf mana kar deta hai. Storyboard pasand aane ke baad hi `-Force` lagao.
- **Render slow ho sakta hai.** Render ka waqt scene ki complexity aur machine par depend karta hai. Script HyperFrames ko capture setup ke liye 4 minute tak ka timeout deta hai.
- Song lamba ho (75s se zyada) to `new` warning deta hai. 30-75 second ka hissa sabse achha rehta hai.
- `list` aur `stills` film ki duration ke andar ke scenes lete hain. Sky mein scene ka camera move pehle rokne ke liye `SC` entry mein `e` add karo, jaise `{a:20,e:23,m:'rose',...}`.
- Kuch blank safed dikhe to `<project>\stills_*.log` aur `<project>\render.log` dekho; safed frame ka matlab aksar script error hota hai.
- Har project ke andar `stills_storyboard\`, `stills_check\` (aur unke andar HyperFrames ka apna `contact-sheet.jpg`) aur `*.log` bante hain; unhe delete kar sakte ho.
- HyperFrames ka `[StaticGuard] ... window.__timelines` wala message is canvas film ke liye harmless hai; script use chhupa deta hai.

## Purane commands (manual)

`scripts\stills.sh` (Mac/bash) aur `scripts\transcribe.py` waise hi hain jaise SKILL.md mein likhe hain; upar wale scripts unhi ke upar bane hain.
