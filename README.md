# expert-couscous — Watch Lab multi-tool kit

One iPhone app with three tools:

| Tab | What it does | Talks to |
|---|---|---|
| **Watch** | Configure the round smartwatch/pendant: faces, clock, battery, navigation, stopwatch/timer | **Seeed XIAO ESP32-S3 (Sense) + Round Display** over Bluetooth LE |
| **Desk** | PC panel: Claude Code / Codex approvals, CPU/RAM/GPU/disk/network, media + volume, shortcuts | **PhoneBox** desktop agent ([ersinkoc/phonebox](https://github.com/ersinkoc/phonebox), MIT) over Wi-Fi |
| **Cameras** | Security panel: live view of IP cameras, full screen | PhoneBox Camera widgets ← **DFRobot ESP32-S3 AI Camera (DFR1154)** over RTSP |

```
expert-couscous/
├── app/                        # Flutter iOS app ("Watch Lab")
│   ├── lib/                    #   Watch: BLE client, face designer, nav, stopwatch/timer
│   │   ├── kit_home.dart       #   tab shell (Watch | Desk | Cameras)
│   │   ├── desk_page.dart      #   Desk tab
│   │   ├── camera_page.dart    #   Cameras tab
│   │   └── phonebox/           #   PhoneBox client: pairing, pinned HTTPS, polling
│   ├── test/                   #   unit + widget tests (run in CI-style `flutter test`)
│   └── test_live/              #   live end-to-end check against a running PhoneBox
├── firmware/
│   ├── RoundWatchESP32/        # Arduino (ESP32-S3) watch firmware
│   └── DFR1154CameraNode/      # Camera firmware: Telegram + motion trigger + RTSP live stream
├── docs/SETUP.md               # full step-by-step setup (start here)
└── .github/workflows/
    └── ios-build.yml           # builds an unsigned .ipa on a macOS runner
```

**→ Full instructions: [docs/SETUP.md](docs/SETUP.md)** (build, flash, PhoneBox, camera, install on the iPhone, pairing, troubleshooting).
**→ Project state, protocol details, to-do list: [HANDOFF.md](HANDOFF.md).**

## Features

**Watch**
- Two watch faces — **Digital** and **Pendant** (analog) — each with per-element
  layout (position/size/colour/visibility) designed live from the app.
- Live clock sync, battery %, screen brightness, 12/24 h, screen-sleep timer.
- Turn-by-turn **navigation** overlay driven by the app (Apple Maps).
- **Stopwatch + countdown timer**, controllable from the watch and the app, mirrored both ways over BLE.

**Desk** (needs PhoneBox running on the PC)
- Approve or deny **Claude Code / Codex / OpenCode** permission prompts from the phone; high-risk ones ask twice.
- Live **PC stats**: CPU (+ temp), RAM, GPU, disks, network up/down, ping.
- **Media** (play/pause, next, previous) and **volume** (slider, mute).
- Your PhoneBox **shortcuts** as a button grid (commands stay on the PC; the phone only sends an id).

**Cameras** (needs PhoneBox + an RTSP camera)
- Live tiles with LIVE / STALE / NO SIGNAL badge and timestamp; tap for full screen.
- The camera's address and password stay on the PC; the phone only gets pictures.

**Security**
- Pairing by QR code with a check code; HTTPS pinned to the PC's certificate fingerprint (no other certificate is
  ever trusted); the token lives in the iOS Keychain. PhoneBox is only polled while Desk/Cameras is on screen.
- Camera RTSP stream needs a login; **privacy mode** on the camera stops photos *and* the stream.

## Quick reference

| Thing | Value |
|---|---|
| Watch board | XIAO ESP32-S3, **COM17** (never flash COM3) |
| Camera board | DFR1154, **COM5**, `192.168.1.20`, `dfrobotcam.local` |
| Camera stream | `rtsp://cam:<RTSP_PASS>@192.168.1.20:554/` (password in git-ignored `secrets.h`) |
| PhoneBox settings | http://127.0.0.1:8775/ (agent started with `--port 8775`; 8765 is BenchFlow) |
| PhoneBox Wi-Fi API | port **8766** |
| iOS build | push to `main` → Actions → artifact **`watch-lab-ipa`** → Sideloadly |

Local checks: `cd app && flutter pub get && flutter analyze && flutter test`.
