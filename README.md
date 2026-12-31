# 声写 VoiceKeys · iOS 语音输入法键盘

一款给 iPhone 用的极简语音键盘：**按住说话，松开上屏**。识别用系统自带的 Speech 框架（支持设备端离线识别），不经过任何第三方服务器，不需要 API Key。构建由 GitHub Actions 自动完成，产出未签名 IPA，用 ESign / Sideloadly / AltStore 等工具用自己的 Apple ID 重签即可安装。

> 适用于 iOS 16 及以上（在 iOS 26 上开发与测试）。

## 功能

- 按住蓝色麦克风说话，松开即把识别文字写入当前输入框
- 轻点一下麦克风 = 保持连续识别，再点一次结束（适合说长句）
- 边说边实时上屏（可在键盘顶栏切换「实时上屏 开/关」）
- 按住后手指滑出按钮再松开 = 取消本次输入
- 中文 / 英文识别一键切换（「中 / EN」键）
- 常用标点（，。？！）、退格（支持长按连删）、空格、换行
- 地球键切换输入法、收起键盘键
- 宿主 App 内置：权限向导、键盘添加步骤、试说测试

## 安装（侧载）

1. 打开本仓库的 [Releases](../../releases) 页面，下载最新一次构建的 `VoiceKeys-unsigned.ipa`
2. 用 ESign / Sideloadly / AltStore 等工具，以你自己的 Apple ID 对 IPA 重签并安装到手机
   - 注：本 App 带有键盘扩展（App Extension），**不能**放进 LiveContainer 里运行，请正常安装（与普通 App 一样出现在桌面）
   - 免费 Apple ID 签名 7 天过期，到期需重新签名安装
3. 打开桌面上的「声写」App，依次授权 **麦克风** 和 **语音识别**，并点「开始试说」确认能正常识别
4. 打开系统 `设置 → 通用 → 键盘 → 键盘 → 添加新键盘…`，选择「声写键盘」
5. 点开「声写键盘」，打开 **允许完全访问**（键盘扩展使用麦克风必须开启此项）
6. 在任意输入框长按左下角 🌐 切换到「声写键盘」，按住蓝色麦克风说话即可

## 常见问题

**为什么必须开「允许完全访问」？**
iOS 规定键盘扩展只有在「允许完全访问」时才允许访问麦克风和网络，否则无法语音输入。

**识别是在线还是离线？**
优先使用系统设备端离线识别（设备支持时）；若系统未提供离线模型则走苹果的在线识别服务。无论哪种，都不会把数据发给第三方。

**为什么在键盘里第一次说话提示未授权？**
iOS 不允许键盘扩展自己弹出权限弹窗，请先打开「声写」App 完成麦克风和语音识别授权。

**「实时上屏」是什么？**
开启时，识别过程中的文字会实时写入输入框并不断修正；个别 App 的输入框对连续删除/写入支持较差时，可以在键盘顶栏把它关掉，改为「识别完成后一次性上屏」。

## 自行构建

仓库使用 [XcodeGen](https://github.com/yonaskolb/XcodeGen) 的 `project.yml` 生成 Xcode 工程，无需提交 `.xcodeproj`。

- 自动：向 `main` 分支推送后，GitHub Actions（`.github/workflows/build.yml`）会自动在 macOS runner 上编译、打包 `VoiceKeys-unsigned.ipa`、上传 artifact 并发布 Release；构建失败时会自动开 issue 贴上错误日志。
- 本地（需要 macOS + Xcode 15 或更高）：

```bash
brew install xcodegen
mkdir -p App/Assets.xcassets/AppIcon.appiconset
python3 -c "import base64;open('App/Assets.xcassets/AppIcon.appiconset/AppIcon.png','wb').write(base64.b64decode(open('design/AppIcon.b64').read()))"
xcodegen generate
open VoiceKeys.xcodeproj   # 在 Xcode 里选自己的 Team 真机运行
```

## 目录结构

```
App/        宿主 App（SwiftUI：权限向导 + 试说）
Keyboard/   键盘扩展（UIInputViewController）
Shared/     录音 + 语音识别引擎（SpeechEngine，宿主与键盘共用）
Config/     Info.plist
design/     App 图标（base64，CI 里还原为 png）
.github/workflows/build.yml   自动构建未签名 IPA
project.yml XcodeGen 工程描述
```
