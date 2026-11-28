# Setup guide — Watch Lab multi-tool kit

Everything needed to build, flash, install and connect the three parts:
the **iPhone app**, the **PhoneBox** agent on the PC, and the **DFR1154 camera**
(the round watch has its own section in [HANDOFF.md](../HANDOFF.md)).

Paths below are for this PC (Windows, user `prade`). Tools used:

| Tool | Where |
|---|---|
| Flutter SDK | `C:\src\flutter\bin` (prefix PowerShell calls with `$env:Path = "C:\src\flutter\bin;" + $env:Path`) |
| arduino-cli | `C:\Users\prade\AppData\Local\Programs\arduino-cli\arduino-cli.exe` |
| Arduino libraries | `C:\Users\prade\Documents\Arduino\libraries` (WiFiManager, ArduinoJson 7, lvgl 8.3, TFT_eSPI, Seeed Round display) |
| esptool | `%LOCALAPPDATA%\Arduino15\packages\esp32\tools\esptool_py\5.3.0\esptool.exe` |
| ffmpeg | on PATH (winget) — PhoneBox needs it for cameras |
| Sideloadly + iTunes (from apple.com) | for installing the app on the iPhone |

---

## 1. Build the iPhone app

The app is built in the cloud — no Mac needed.

1. Make changes in `app/`, then check them locally:
   ```powershell
   $env:Path = "C:\src\flutter\bin;" + $env:Path
   cd C:\Users\prade\Desktop\expert-couscous\app
   flutter pub get
   flutter analyze      # must say "No issues found!"
   flutter test         # includes iPhone-width (375 px) overflow checks
   ```
2. Commit and push to `main`:
   ```powershell
   git -C C:\Users\prade\Desktop\expert-couscous push origin main
   ```
   Any push that touches `app/**` starts **GitHub Actions → "ios-build"** (macOS runner, ~5 min).
3. Open the run under the repo's **Actions** tab. When it is green, download the artifact
   **`watch-lab-ipa`** (needs a signed-in browser). You get `watch-lab-ipa.zip` in Downloads; unzip it to get the `.ipa`.

   First kit build: run `46167130574` (commit `a69286f`, 2026-11-28, all steps green, artifact 7.9 MB).

## 2. Install the app on the iPhone (Sideloadly)

1. Install **iTunes from apple.com** (not the Microsoft Store) and **Sideloadly** (sideloadly.io).
2. Plug in the iPhone, unlock it, tap **Trust**, enter the passcode.
3. Sideloadly: drag in the `.ipa`, enter your Apple ID, click **Start**, sign in (+ 2FA), wait for **Done**.
4. iOS 16 or newer: Settings → Privacy & Security → **Developer Mode** → on (the phone restarts).
   iOS 15 (e.g. iPhone 7) has no Developer Mode — skip.
5. Settings → General → **VPN & Device Management** (iOS 15: "Device Management") → your Apple ID → **Trust**.
6. A free Apple ID signs apps for **7 days** (max 3 sideloaded apps): re-sideload weekly, use Sideloadly's
   auto-refresh, or a paid Apple Developer account (1 year).

On first use iOS asks for **Bluetooth** (Watch tab), **Camera** (QR scan) and **Local Network** (Desk/Cameras) — allow all three.

## 3. PhoneBox on the PC (Desk + Cameras)

PhoneBox is the desktop agent the Desk and Cameras tabs talk to.

### Install (done 2026-11-28, v0.9.32)
```powershell
# from a normal (not administrator) PowerShell; checks the release SHA-256, installs to %LOCALAPPDATA%\PhoneBox\app
git clone --depth 1 https://github.com/ersinkoc/phonebox.git $env:TEMP\phonebox
powershell -NoProfile -ExecutionPolicy Bypass -File $env:TEMP\phonebox\setup.ps1 -Yes -NoPhone -NoAutostart -NoStart
```
`-Yes` also installs adb (Google Platform-Tools) — only needed for Android phones over USB.
`-NoAutostart -NoStart` because PhoneBox's default port **8765** is used by **BenchFlow** (bench-agent).

### Start it (on port 8775)
```powershell
& "$env:LOCALAPPDATA\PhoneBox\app\PhoneBoxAgent.exe" --port 8775
```
- Settings page: **http://127.0.0.1:8775/**
- Restarts and updates from PhoneBox keep `--port 8775`.
- **Do not** use PhoneBox's own "start at login" — it would start on 8765 and clash with BenchFlow.
- Start at login (optional): put a shortcut in the Startup folder (`Win+R` → `shell:startup`) with target
  `%LOCALAPPDATA%\PhoneBox\app\PhoneBoxAgent.exe --port 8775`. Until then PhoneBox stops when you sign out.

### Settings already applied
- **Wi-Fi & Tailscale: on**, Wi-Fi port **8766** (the phone API; settings stay local-only on 127.0.0.1:8775).
  When Windows asks about the firewall, allow **Private networks** only.
- **Cameras**: "DFRobot Cam" → `rtsp://cam:<RTSP_PASS>@192.168.1.20:554/`, TCP, 8 fps.
- **Page "Security"** (id `security`) with a full-page **Camera** widget (`cam1`) → the app's Cameras tab shows it.

### Claude Code approvals on the phone (optional)
PhoneBox settings → Claude → **Install hook**. This adds a `PermissionRequest` hook to `~/.claude/settings.json`
(PhoneBox keeps a backup). Unanswered prompts fall back to the terminal as usual.

## 4. Pair the iPhone with PhoneBox

1. On the PC: http://127.0.0.1:8775/ → General → **Wi-Fi & Tailscale** → **Pair a phone over Wi-Fi**. A QR code and a
   check code (e.g. `1FED 0FE6`) appear. The code works once and expires after 5 minutes.
2. On the iPhone (same Wi-Fi): app → **Desk** tab → **Scan QR code** (or **Paste link**).
3. Check that the code shown in the app matches the PC, tap **It matches**.
4. Desk shows the PC; Cameras shows the live camera. "Unpair" is in the Desk tab's ⋮ menu.

Optional, in PhoneBox → Phones: the app appears as **"WatchLab (iPhone)"**. With no pages assigned it sees all pages.
A test entry **"watchlab-selftest"** (from the live test below) can be deleted.

## 5. The DFR1154 camera (firmware Stage 5)

Firmware: `firmware/DFR1154CameraNode/`. It keeps everything from Stage 3 (Telegram bot `/photo` `/sensor` `/status`
`/privacy on|off` `/help`, the C6 motion node's `GET /trigger`, IR night shots) and adds:

| New | Details |
|---|---|
| RTSP live stream | `rtsp://cam:<RTSP_PASS>@<ip>:554/`, MJPEG 800×600, ~8–12 fps, login required, own FreeRTOS task |
| `GET /snapshot` | one JPEG (blocked in privacy mode) |
| Privacy mode | now also stops the stream |
| IR | turns on while someone watches in the dark (light value from the C6) |
| Serial `STAT` | prints stream frame count, heap, PSRAM |

### Secrets
`secrets.h` (git-ignored) holds `BOT_TOKEN`, `CHAT_ID`, `RTSP_USER`, `RTSP_PASS`.
Template: `secrets.example.h` — copy it to `secrets.h` and fill it in on a new machine.

### Build + flash (board on COM5)
```powershell
$cli = "C:\Users\prade\AppData\Local\Programs\arduino-cli\arduino-cli.exe"
$fq  = "esp32:esp32:esp32s3:PSRAM=opi,FlashSize=16M,PartitionScheme=huge_app,CDCOnBoot=cdc"
cd C:\Users\prade\Desktop\expert-couscous
& $cli compile --fqbn $fq --libraries "C:\Users\prade\Documents\Arduino\libraries" firmware/DFR1154CameraNode
& $cli upload  --fqbn $fq --port COM5 firmware/DFR1154CameraNode
```
The "seeedstudio index 403" message is harmless. Wi-Fi and privacy settings survive a reflash.
Boot log (115200 baud) should end with `RTSP up: rtsp://…@192.168.1.20:554/` and `Ready.`

### Wi-Fi setup on a new network
If the camera has no saved Wi-Fi it opens the AP **DFRobotCam-Setup** (password `12345678`) → 192.168.4.1 → pick the
network. Send `CLR` on the serial port to wipe the saved Wi-Fi.

### Check the stream from the PC
```powershell
ffmpeg -rtsp_transport tcp -i "rtsp://cam:<RTSP_PASS>@192.168.1.20:554/" -frames:v 10 test_%02d.jpg
```
Or open the same URL in VLC (Media → Open Network Stream).

### RTSP library note
`src/rtsp/` is a vendored copy of **ESP32-RTSPServer 1.3.5** (rjsachse, MIT) with one fix in `genUtils.cpp`:
`extractSessionID()` used to cut the request off after the `Session:` header, so clients that send
`Authorization` after it (ffmpeg, and so PhoneBox) got **401 on PLAY**. Keep using the vendored copy.

### Going back to Stage 3
The previous sketch (and the C6 `MotionNode.ino`) is in `C:\Users\prade\Downloads\DFRobot_Motion_Cam`.
Flash it with the same FQBN. (A raw flash backup could not be read over the S3's USB-CDC.)

## 6. Live end-to-end test (no iPhone needed)

Checks pairing (and that a wrong certificate is refused), state, config, approvals and a camera frame through PhoneBox,
using the app's own Dart client:
```powershell
$env:Path = "C:\src\flutter\bin;" + $env:Path
$env:PB_LINK = (Invoke-RestMethod -Method Post http://127.0.0.1:8775/api/pair/start).link
cd C:\Users\prade\Desktop\expert-couscous\app
flutter test test_live/phonebox_live_test.dart
```
Last run (2026-11-28): paired with PRADEEP, CPU 22.3 %, 12 shortcuts, `security/cam1` found, 22 KB camera frame.

## 7. Troubleshooting

| Symptom | Fix |
|---|---|
| Desk says **Offline** | PhoneBox not running (start it with `--port 8775`), phone not on the same Wi-Fi, or the firewall blocked port 8766 (allow *Private*) |
| Pairing: "refused the pairing code" | Codes are single-use and expire after 5 min — start pairing again on the PC |
| Pairing: "certificate does not match" | The QR is from another PC/agent — scan the current one |
| iOS never asked for Local Network | Settings → Watch Lab → **Local Network** on |
| Cameras: "no Camera widget" | PhoneBox → a page with a Camera widget must be enabled for this phone |
| Cameras: "Starting the camera…" for long | ffmpeg connecting; check the camera is on (`http://192.168.1.20/`) and privacy mode is off |
| Camera tile **NO SIGNAL**, PhoneBox log says 401 | RTSP password in PhoneBox ≠ `RTSP_PASS` in `secrets.h` |
| Camera not on any COM port | Use a data USB-C cable, plug straight into the PC (not a hub); BOOT+RST for download mode |
| Approvals never show | Install the hook (PhoneBox → Claude → Install hook) |
| App stops opening after a week | Free Apple ID signing expired — re-sideload |
