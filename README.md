<p align="center">
  <img src="docs/hero.svg" alt="VoiceBridge – talk to your phone, type on your computer" width="100%">
</p>

<p align="center">
  <b>Use your phone's voice typing to type on your Mac or Windows PC.</b><br>
  Scan a QR code, talk into your phone keyboard, and the text lands in whatever input box is focused on your computer.
</p>

<p align="center">
  <a href="../../releases/latest"><img alt="Release" src="https://img.shields.io/github/v/release/diegoyleowu/VoiceBridge?color=0a8f6f"></a>
  <a href="LICENSE"><img alt="License: MIT" src="https://img.shields.io/badge/license-MIT-blue"></a>
  <img alt="Platforms" src="https://img.shields.io/badge/platform-macOS%20%7C%20Windows-lightgrey">
  <a href="../../actions/workflows/build.yml"><img alt="Build" src="https://github.com/diegoyleowu/VoiceBridge/actions/workflows/build.yml/badge.svg"></a>
  <a href="https://github.com/jaywcjlove/awesome-mac#voice-to-text"><img alt="Featured in awesome-mac" src="https://img.shields.io/badge/featured%20in-awesome--mac-ff69b4?logo=apple&logoColor=white"></a>
</p>

<p align="center"><a href="README.zh-CN.md">简体中文</a> · English</p>

---

## Why

Desktop dictation is often mediocre, but your phone keyboard's voice input is excellent in dozens of languages. VoiceBridge connects the two: **dictate on the phone, get the text on the computer** – into ChatGPT, Claude, Gemini, Cursor, VS Code, a terminal, WeChat, Notes… anything with a text cursor.

- 📱 **Nothing to install on the phone** – it's a web page, scanned from a QR code.
- 🎙️ **Uses your phone keyboard's own voice input** – accuracy, punctuation and mixed-language dictation you already trust.
- 🔒 **LAN only** – no cloud, no account, no telemetry. Protected by a random pairing code.
- ⚡ **One tap to paste, one tap to send** – "Send" presses Enter for you, so you can run a whole conversation by voice.
- 🌍 **20 languages built in (with RTL Arabic)** – phone page and Mac/Windows desktop UI automatically match your device language, with a manual switcher on the phone.
- 🖥️ **macOS and Windows**, tiny native tray / menu-bar app.

<p align="center">
  <img src="docs/phone-en.png" alt="VoiceBridge phone page" width="300">
</p>

## How it works

```text
 phone keyboard mic ──► phone browser ──(Wi-Fi, HTTP + pairing code)──► VoiceBridge on your computer
                                                                             │
                                          sets clipboard, then presses Ctrl/⌘+V (and Enter on "Send")
                                                                             ▼
                                                                focused input box on your computer
```

## Quick start

1. Download the latest build from **[Releases](../../releases/latest)**:

   | System | File |
   | --- | --- |
   | Windows 10/11 (x64) | `VoiceBridge-windows-x64.zip` |
   | macOS 12+ | `VoiceBridge-macos.zip` |

2. Start VoiceBridge. A QR code appears (tray / menu-bar icon → *Pair phone*).
3. Put your phone and computer on the **same Wi-Fi**, scan the QR code, open the link.
4. Click an input box on your computer, tap the text area on the phone, press the 🎤 on the phone keyboard and talk.
5. Tap **Type on computer**. Tap **Send (Enter)** to submit.

<details>
<summary><b>Windows notes</b></summary>

- Windows Firewall asks the first time: allow **Private networks**, otherwise the phone can't connect.
- SmartScreen may warn because the app isn't code-signed: **More info → Run anyway**.
- If the foreground app runs *as administrator*, Windows blocks simulated keys; the text is then only copied and you press `Ctrl+V` yourself.
- Tray menu: pair phone, start at login, reset pairing, quit.
- Status: **beta** – the Windows build is new, please [report issues](../../issues).
</details>

<details>
<summary><b>macOS notes</b></summary>

- The app isn't notarized: **right-click → Open** the first time.
- Allow *local network* access when asked.
- Enable VoiceBridge in *System Settings → Privacy & Security → Accessibility* so it can press ⌘V / Return. Without it, text is only copied to the clipboard.
</details>

## FAQ

**Does it work over mobile data or outside my home?** No, by design: the phone and the computer must be on the same local network.

**Which phones work?** Any phone with a browser and a voice-capable keyboard – Android (Gboard, vivo/Xiaomi/Huawei keyboards, iFlytek, WeChat keyboard…) and iPhone.

**Is my voice sent to your server?** There is no server. Speech recognition is done by your phone keyboard; VoiceBridge only receives the resulting text over your LAN.

**How is this different from KDE Connect / Remote Mouse?** Those need an app on the phone and are built around remote control. VoiceBridge is a single-purpose "phone dictation → computer cursor" tool that works from a browser.

**It pastes into the wrong window / doesn't paste.** It pastes into the window that has focus on the computer when you tap the button. Finder, the desktop and system dialogs are excluded; in that case the text is only copied.

## Security

VoiceBridge opens a small HTTP server on your LAN (port `48627`) that can paste text and press Enter on your computer:

- Requests must carry the random **pairing code** from the QR code (`X-Pair` header), and wrong `Host` / `Origin` headers are rejected.
- Don't share screenshots of the QR code. Use *Reset pairing* to invalidate all phones.
- Traffic is plain HTTP. **Only use it on Wi-Fi you trust**, not on public networks.
- It never reads your screen or files; it only writes the clipboard and simulates Ctrl/⌘+V and Enter.

## Build from source

```bash
# Windows exe (cross-compiles from any OS with Go installed)
GOOS=windows GOARCH=amd64 go build -ldflags "-H=windowsgui -s -w" -o dist/VoiceBridge.exe ./windows

# macOS app (needs Xcode command line tools)
./mac/build.sh
```

| Folder | What |
| --- | --- |
| `web/` | Phone page (`index.html`) and desktop translations (`desktop.json`) in 20 languages |
| `mac/` | Swift menu-bar app |
| `windows/` | Go tray app |

Pushing a `v*` tag builds both apps on GitHub Actions and attaches them to a release.

## Supported languages

English, 简体中文, 繁體中文, Español, Português, Français, Deutsch, Italiano, Русский, Українська, Polski, Nederlands, Türkçe, العربية (RTL), हिन्दी, Bahasa Indonesia, Tiếng Việt, ไทย, 日本語, 한국어.

## Roadmap

- [x] Localized phone & desktop UI (20 languages, RTL support)
- [ ] Linux support
- [ ] Optional HTTPS / one-time pairing for extra safety
- [ ] App allow/deny list

Ideas and pull requests are very welcome.

## License

[MIT](LICENSE)

If VoiceBridge saves you time, a ⭐ on GitHub helps others find it.
