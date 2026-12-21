<div align="center">

# VoiceBridge-CC

用手机输入法的语音在Mac当前光标处直接打字，手机不用装App，全程只走局域网。

[![Release](https://img.shields.io/github/v/release/hllqkb/VoiceBridge-CC)](https://github.com/hllqkb/VoiceBridge-CC/releases/latest) [![License: MIT](https://img.shields.io/badge/license-MIT-blue)](#致谢与协议) [![Platform: macOS 12+](https://img.shields.io/badge/platform-macOS%2012%2B-lightgrey)](#下载安装)

[下载](#下载安装) · [和原版的区别](#和原版voicebridge的对比) · [使用方法](#使用方法)

<table>
  <tr>
    <td align="center" valign="top">
      <img src="docs/screens/20-buttons-light.png" width="260" alt="手机主界面"><br>
      <sub>手机主界面</sub>
    </td>
    <td align="center" valign="top">
      <img src="docs/screens/14-window-switcher-light.png" width="260" alt="切换窗口"><br>
      <sub>切换窗口</sub>
    </td>
    <td align="center" valign="top">
      <img src="docs/screens/mac-window-with-code-light.png" width="260" alt="Mac配对窗口"><br>
      <sub>Mac配对窗口</sub>
    </td>
  </tr>
</table>

</div>

## 我为什么做它

我的电脑麦克风收音不太好，手机收音好得多，平时用豆包输入法语音打字也很准。我一直想对着手机输入法说话让文字马上跳到电脑上，后来搜到了diegoyleowu开源的[VoiceBridge](https://github.com/diegoyleowu/VoiceBridge)。用了一阵子，我嫌它延迟偏高、老断连，有时候正说着话页面突然提示要连接到Wi-Fi，发出去的字想改两下也懒得再去摸电脑键盘，希望手机页面上能直接改。再加上想美化界面、理顺设置页分类、加上手输配对码，我就基于VoiceBridge把这些全改了一遍，放到个人GitHub上叫[VoiceBridge-CC](https://github.com/hllqkb/VoiceBridge-CC)。

## 这是什么

Mac上跑一个小程序，菜单栏和程序坞里都有它的图标，在局域网里开一个网页。手机浏览器打开这个网页，直接用豆包、讯飞、微信输入法或系统键盘的语音说话，识别出的文字就会发到Mac并粘贴到当前光标处，没有云端，也没有账号。

原版的Windows代码还在仓库里，但没跟着改，新页面和它不兼容，Windows用户请用原版[VoiceBridge](https://github.com/diegoyleowu/VoiceBridge)。

## 和原版VoiceBridge的对比

| 功能 | 原版VoiceBridge | VoiceBridge-CC |
| --- | --- | --- |
| 发送 | 点输入到电脑，发完输入框清空 | 点输入到电脑，发完字留在输入框里 |
| 改已发出的字 | 不能 | 在同一个框里改，点按钮只同步改动 |
| 连接 | 每秒新建连接，抖一下就提示连Wi-Fi | WebSocket长连接，心跳重连，断线排队补发 |
| 重启后多久能连 | 约30秒 | 1秒内 |
| 配对 | 只能扫码 | 扫码或手输6位配对码 |
| 回车 | 有时间和窗口限制，常常按不了 | 任何时候都能按 |
| 常用语 | 没有 | 一排短句，点一下输入并回车 |
| 切换窗口 | 没有 | 手机上切电脑程序、窗口和iTerm2分屏 |
| https | 没有 | 可选，开了能保持屏幕常亮、添加到主屏幕 |
| 剪贴板 | 粘贴后剪贴板被覆盖 | 粘贴后自动还原 |
| Mac窗口 | 固定一个窗口 | 能收成一行状态条，配对后自动收起 |
| 界面 | 20种语言 | 只有中英文，暖色配色，跟随深色模式 |
| 开机自动启动 | 没有 | 有开关，默认关，开机后在后台启动 |
| 电脑换了地址 | 要重新扫码 | 认得配过对的手机，自动连上 |
| 外网访问 | 没有，只能同一个Wi-Fi | 可选，走Cloudflare隧道，手机用流量也能连 |
| 平台 | macOS和Windows | 只支持macOS 12及以上 |

### 在手机上改已发出的字

输入框下面有两个一样大的按钮。发送（回车）是主按钮，把框里的字输入到电脑再按回车，框是空的就只按回车。输入到电脑只输入不按回车，适合往文档里写字，或者发完还想改。

键盘弹出来以后，页面会缩到键盘上面那块，两个按钮横着铺满、贴在键盘正上方，不管输入法多高都一样，拇指往键盘上沿一摸就能点到，不用低头看：左边输入到电脑，右边发送。撤销、清空这些小按钮挪到输入框上面，手指偏高一点碰到的是字，不会误点清空。

<img src="docs/screens/21-keyboard-light.png" width="260" alt="键盘弹出时按钮贴在键盘上方">

点输入到电脑以后，字会输入到电脑，也会留在输入框里。要改就直接在这个框里改，或者接着说，这时按钮变成更新到电脑，点一下，Mac端会自动按方向键和退格键删掉旧字、粘贴新字，只改有变化的部分。用输入法一键清空输入框再点按钮，电脑上这段字也会一起删掉。

点发送（回车）会先把没发的改动同步过去，再在电脑上按回车，然后输入框清空，这一段进入只读历史。点结束本段、切换窗口或10分钟不动，这一段也会结束，没发出去的字会留在输入框里，不会丢。历史里的内容可以复制或放回输入框。

<img src="docs/screens/18-main-unsent-light.png" width="260" alt="改了还没发送时的输入框">

### 常用语

默认带三条短句（继续、可以归档吗、好的，开干），长按短句只会放进输入框，不会直接发出去。在设置面板的输入分组里可以增删短句、改字和调顺序。短句列表存在电脑上，换一部手机打开也还在。

<img src="docs/screens/19-settings-light.png" width="260" alt="设置面板">

### 切换窗口

点页面右上角显示当前程序名的按钮会列出电脑上开着的程序和窗口，点哪个就切到哪个，最小化的窗口会先恢复。第一次切iTerm2标签页或分屏时，要在电脑系统设置的隐私与安全性、自动化里允许VoiceBridge控制iTerm2，没允许就只能切到窗口这一层。切换后当前这一段会自动结束。

### 可选的https

默认走http，想启用时在设置的连接分组点启用https，按引导页步骤在手机上装一次电脑生成的证书，之后打开链接会自动转到https。这张证书只对局域网地址有效，泄露了也不能冒充外面的网站。屏幕常亮开关默认关闭，装好证书后去设置里打开即可，设置里也能随时改回http。

<img src="docs/screens/12-https-landing-light.png" width="260" alt="启用https的引导页">

### 配对码

Mac配对窗口和菜单栏菜单里都会显示链接和配对码，都能一键复制，手机浏览器打开链接后填入配对码就能连上。配对码只在打开配对窗口或菜单后的10分钟内有效，1分钟内输错5次锁60秒，点重置配对会换新码和新密钥并断开所有已连手机。配对窗口右上角可以手动收起，自动收起行为可以在菜单栏里关掉。

<img src="docs/screens/mac-window-compact-light.png" width="260" alt="Mac窗口收起后的状态条">

### 常用设备免配对码

手机连上过一次，电脑就按手机的网卡地址记住它。之后电脑换了地址，或者你在http和https之间切换，手机打开新链接时会先问电脑，认得就直接连上，不用输码也不用点确认。

电脑菜单栏的常用设备里能看到记住了哪些手机，每台都能单独忘记，也能一次全忘，点重置配对也会全部忘记。手机设置的连接分组里能看到这台手机有没有被记住。安卓连每个新Wi-Fi都会换一个网卡地址，所以每换一个新Wi-Fi要配一次。

<img src="docs/screens/16-remembered-phone-light.png" width="260" alt="手机设置里的免配对码重连">

### 开机自动启动

菜单栏和配对窗口里都有开机自动启动的开关，默认关。打开后开机时在后台启动，不弹窗口。要是在系统设置的登录项里把它关了，菜单里会提示，点一下就能打开登录项设置。

<img src="docs/screens/mac-window-login-devices-light.png" width="260" alt="配对窗口里的开机自动启动和常用设备">

### 程序坞和Command+Tab

VoiceBridge运行时程序坞里有图标，按Command+Tab也能切到，点程序坞图标会打开配对窗口。只想留在菜单栏的话，在菜单栏的麦克风菜单里取消勾选在程序坞显示，马上生效，下次打开也记得。VoiceBridge自己在最前面时，手机发来的字不会输入到它的窗口里，回车也不会按，手机上会提示你先切到要输入的窗口。

### 外网访问

默认只能在同一个Wi-Fi里用。想让手机用流量或者别的网络也能连，可以打开外网访问：电脑上跑一个Cloudflare隧道，手机打开一个固定的https网址。需要一个解析托管在Cloudflare的域名，免费套餐就行。这个功能默认关。

设置只做一次：

```bash
brew install cloudflared
# 浏览器会打开Cloudflare，选你的域名点授权
cloudflared tunnel login
# 换成你自己的子域名
bash /Applications/VoiceBridge.app/Contents/Resources/tunnel-setup.sh vb.example.com
```

脚本会建一个叫voicebridge的隧道，把这个子域名指过去，再把配置写到`~/Library/Application Support/VoiceBridge/tunnel.yml`。它不会替你打开开关。

之后在配对窗口或菜单栏里打开外网访问。状态变成已开启以后，窗口里的二维码和链接会换成https网址，手机扫码就能连。关掉开关或者退出VoiceBridge，隧道跟着停，网址也就打不开了。局域网的链接和已经配好的手机不受影响。

<img src="docs/screens/mac-window-public-light.png" width="260" alt="打开外网访问后的配对窗口">

几件要知道的事：

- 外网只认二维码里的密钥，不收6位配对码，也不按网卡地址认手机。所以第一次要在电脑前扫码，手机浏览器会记住密钥，之后直接打开网址就行。
- 给隧道用的两个端口（48631和48632）只开在电脑本机，局域网里的其他设备连不到。
- 没带密钥的连接10秒内会被断开，同时最多只留8个在等。
- 文字会经过Cloudflare的服务器，它在中间解密再转发，能看到明文。介意的话别开。
- 这等于给电脑开了一个从外面进来的入口。公司电脑先确认公司允不允许。

## 下载安装

1. 去[Releases页面](https://github.com/hllqkb/VoiceBridge-CC/releases/latest)下载`VoiceBridge-CC-版本号-macos.zip`，解压后把`VoiceBridge.app`拖进应用程序文件夹。支持macOS 12及以上。
2. 这个版本没有付费的苹果开发者签名，也没有经过苹果公证，第一次打开会被系统拦一下，提示无法验证开发者。两种办法任选一种：
   - 在终端里去掉下载带上的隔离属性，然后正常双击打开：

     ```bash
     xattr -dr com.apple.quarantine /Applications/VoiceBridge.app
     ```

   - 不用终端：先双击打开一次，被拦后去系统设置里的隐私与安全性，拉到最下面点仍要打开。macOS 14及更早的系统，也可以按住Control键点App，选打开。
3. 打开后开好权限，并让手机和电脑连同一个Wi-Fi：
   - **辅助功能**：去系统设置里的隐私与安全性，点开辅助功能，把VoiceBridge打开。不开这个权限的话，只能把字复制到剪贴板，得自己按Command+V粘贴，回车也按不了。
   - **本地网络**：macOS 15及以上会弹窗问能不能查找本地网络上的设备，点允许，不然手机连不上。

> 升级提示：升级到新版本后，辅助功能的授权通常会失效。在辅助功能列表里选中旧的VoiceBridge点减号删掉，再把新版加回来打开。

<details><summary>自己编译和跑测试</summary>

电脑上要有Xcode命令行工具（`swiftc`）：

```bash
git clone https://github.com/hllqkb/VoiceBridge-CC.git
cd VoiceBridge-CC
bash mac/build.sh 0.9.2
cp -R dist/VoiceBridge.app /Applications/
open /Applications/VoiceBridge.app
```

打开后同样要去辅助功能里把VoiceBridge打开。

每次重新编译后ad-hoc签名都会变，辅助功能授权也会跟着失效。想让授权一直有效，可以在钥匙串里建一个自签名的代码签名证书，编译时用环境变量`VB_SIGN_ID`指定它：

```bash
VB_SIGN_ID=<证书SHA-1> bash mac/build.sh 0.9.2
```

测试：

```bash
swiftc mac/EditPlan.swift mac/WindowState.swift mac/Targets.swift mac/Devices.swift mac/Tunnel.swift mac/tests/main.swift -o /tmp/vb-tests && /tmp/vb-tests
# 协议测试：先起一个不碰键盘和剪贴板的dry-run实例，再跑
dist/VoiceBridge.app/Contents/MacOS/VoiceBridge --dryrun --port 48700 &
node mac/tests/protocol.mjs <电脑的局域网IP>:48700
NODE_EXTRA_CA_CERTS="$HOME/Library/Application Support/VoiceBridge-dryrun/ca.crt" node mac/tests/https.mjs <电脑的局域网IP>:48700
node mac/tests/switcher.mjs <电脑的局域网IP>:48700
# 手机页面测试，要装Google Chrome，或者用环境变量CHROME指定浏览器
node mac/tests/page.mjs <电脑的局域网IP>:48700
# 外网访问测试：起一个带--public-host的dry-run实例（只开本机回环端口，不启动cloudflared）
dist/VoiceBridge.app/Contents/MacOS/VoiceBridge --dryrun --port 48770 --public-host vb.test &
node mac/tests/public.mjs <电脑的局域网IP>:48770
# 常用设备测试要一个锁定时间短的dry-run实例
dist/VoiceBridge.app/Contents/MacOS/VoiceBridge --dryrun --port 48760 --lockout-seconds 3 &
NODE_EXTRA_CA_CERTS="$HOME/Library/Application Support/VoiceBridge-dryrun/ca.crt" node mac/tests/known.mjs <电脑的局域网IP>:48760
```

</details>

## 使用方法

1. 手机和Mac连同一个Wi-Fi。
2. 点Mac菜单栏的麦克风图标，选手机扫码配对，打开配对窗口。
3. 手机扫码，或者在手机浏览器里输入链接，打开后再输配对码。
4. 在Mac上先点一下要输入文字的地方。
5. 在手机网页的输入框里，按住输入法的麦克风说话。

程序用到四个端口：网页走48627，长连接走48628。开了https以后，https网页走48629，加密长连接走48630。开了外网访问以后，本机回环地址上再多两个：48631和48632。

## 已知限制

- 改字的前提是Mac上的光标还停在这段字的末尾。要是你在电脑上点了别处或者自己打了字，改动就会落到错的位置。
- 终端里的多行文字和一些表情符号，方向键不一定一格走一个字，可能会改歪。
- 不开外网访问时，手机和电脑必须在同一个局域网。有些公共场所的Wi-Fi禁止设备之间互相访问，这时连不上，可以开手机热点，或者打开外网访问。
- 外网访问只在电脑上用脚本测过，手机用流量访问的延迟还没实测。国内网络到Cloudflare的速度不稳定，慢的时候发字会有延迟。
- 默认的http在局域网里不加密，靠配对密钥防止别人乱发，介意的话可以在设置里启用https。
- 常用设备靠网卡地址认手机。同一个Wi-Fi里要是有人伪造了你手机的网卡地址，也能连上你的电脑。介意的话在常用设备里把手机都忘掉，只用配对码。
- 放在其他桌面空间或全屏的窗口，系统接口大多读不到，切换列表里只显示程序本身，点它仍能切到这个程序。
- 屏幕常亮和添加到主屏幕目前只在电脑上的Chrome里测过，安卓和iPhone上的效果还没在真机上验证。

## 致谢与协议

本项目基于diegoyleowu开源的[VoiceBridge](https://github.com/diegoyleowu/VoiceBridge)修改而来，感谢原作者做出的好工具。

代码采用MIT协议开源，保留原作者diegoyleowu的版权声明，另加我（hllqkb）的修改版权声明。
