<p align="center">
  <img src="docs/hero.svg" alt="VoiceBridge" width="100%">
</p>

<p align="center">
  <b>用手机的语音输入，直接打字到 Mac / Windows 电脑上。</b><br>
  手机扫码，用手机键盘的麦克风说话，文字就进入电脑上当前光标所在的输入框。
</p>

<p align="center">
  <a href="../../releases/latest"><img alt="Release" src="https://img.shields.io/github/v/release/diegoyleowu/VoiceBridge?color=0a8f6f"></a>
  <a href="LICENSE"><img alt="License: MIT" src="https://img.shields.io/badge/license-MIT-blue"></a>
  <img alt="Platforms" src="https://img.shields.io/badge/platform-macOS%20%7C%20Windows-lightgrey">
  <a href="https://github.com/jaywcjlove/awesome-mac#voice-to-text"><img alt="Featured in awesome-mac" src="https://img.shields.io/badge/featured%20in-awesome--mac-ff69b4?logo=apple&logoColor=white"></a>
</p>

<p align="center">简体中文 · <a href="README.md">English</a></p>

---

## 为什么做这个

电脑自带的语音听写常常不好用，而手机输入法的语音识别又快又准、中英混输也没问题。VoiceBridge 把两者接起来：**手机上说，电脑上出字**，可以输入到 ChatGPT、Claude、Gemini、Cursor、VS Code、终端、微信、备忘录……任何有光标的地方。

- 📱 **手机不用装 App**：扫码后在浏览器里用。
- 🎙️ **沿用手机输入法的语音识别**：准确率、标点、中英混输都是你已经习惯的。
- 🔒 **只走局域网**：没有云端、不用账号、没有任何数据上传，靠随机配对码保护。
- ⚡ **一点粘贴，一点发送**：「发送消息」会替你按回车，可以全程用语音跟 AI 对话。
- 🌍 **内置 20 种语言（含阿拉伯语 RTL 排版）**：手机页面和 Mac / Windows 桌面端都会按系统语言自动切换，手机端还支持手动切换。
- 🖥️ **支持 macOS 和 Windows**，托盘 / 菜单栏小程序，体积很小。

<p align="center">
  <img src="docs/phone-zh.png" alt="手机端页面" width="300">
</p>

## 快速开始

1. 到 **[Releases](../../releases/latest)** 下载：

   | 系统 | 文件 |
   | --- | --- |
   | Windows 10/11 (x64) | `VoiceBridge-windows-x64.zip` |
   | macOS 12+ | `VoiceBridge-macos.zip` |

2. 启动 VoiceBridge，会弹出二维码（托盘 / 菜单栏图标 → 手机扫码配对）。
3. 手机和电脑连**同一个 Wi-Fi**，手机扫码并打开链接。
4. 在电脑上点一下目标输入框，手机上点文本区，按手机键盘的 🎤 说话。
5. 点 **输入到电脑**；点 **发送消息** 会按一次回车。

**Windows 注意**：首次运行防火墙弹窗请允许「专用网络」；SmartScreen 提示请点「更多信息 → 仍要运行」；如果前台程序是「以管理员身份运行」的，系统会拦截模拟按键，此时只复制，需自己按 `Ctrl+V`。Windows 版目前是 **beta**，欢迎提 [Issue](../../issues)。

**macOS 注意**：首次请右键 → 打开；允许本地网络；在「系统设置 → 隐私与安全性 → 辅助功能」里开启 VoiceBridge，否则只能复制、需自己按 ⌘V。

## 支持的语言

简体中文、繁體中文、English、Español（西班牙语）、Português（葡萄牙语）、Français（法语）、Deutsch（德语）、Italiano（意大利语）、Русский（俄语）、Українська（乌克兰语）、Polski（波兰语）、Nederlands（荷兰语）、Türkçe（土耳其语）、العربية（阿拉伯语，支持从右往左 RTL 排版）、हिन्दी（印地语）、Bahasa Indonesia（印尼语）、Tiếng Việt（越南语）、ไทย（泰语）、日本語（日语）、한국어（韩语）。

## 常见问题

- **能用流量或在外面用吗？** 不能，这是刻意设计：手机和电脑必须在同一个局域网。
- **和 KDE Connect 有什么区别？** KDE Connect 要在手机上装 App，偏远程控制；VoiceBridge 只做一件事——手机听写到电脑光标，浏览器就能用。
- **我的语音会上传吗？** 没有服务器。语音识别由手机输入法完成，VoiceBridge 只通过局域网收到识别后的文字。

## 安全说明

VoiceBridge 会在局域网开一个 HTTP 端口（`48627`），能在电脑上粘贴文字并按回车：

- 请求必须带二维码里的随机**配对码**，错误的 `Host` / `Origin` 会被拒绝。
- 不要分享二维码截图；可用「更换配对码」让所有旧手机失效。
- 传输为明文 HTTP，**请只在可信的 Wi-Fi 下使用**。
- 它不会读取屏幕或文件，只写剪贴板并模拟 Ctrl/⌘+V 与回车。

## 从源码构建

```bash
GOOS=windows GOARCH=amd64 go build -ldflags "-H=windowsgui -s -w" -o dist/VoiceBridge.exe ./windows
./mac/build.sh
```

推送 `v*` 标签后，GitHub Actions 会自动构建并发布。欢迎 PR 和建议。

## 许可证

[MIT](LICENSE)

如果它帮你省了时间，欢迎点个 ⭐，让更多人找到它。
