# 声写 VoiceKeys · iOS 语音输入法键盘

一款给 iPhone 用的极简语音键盘：**按住说话，松开上屏**。默认用**豆包（火山引擎）大模型流式语音识别**，也可以切回苹果系统 Speech 识别（离线可用）。构建由 GitHub Actions 自动完成，产出未签名 IPA，用 ESign / Sideloadly / AltStore 等工具用自己的 Apple ID 重签即可安装。

> 适用于 iOS 16 及以上（在 iOS 26 上适配）。

## 功能

- 按住蓝色麦克风说话，松开即把识别文字写入当前输入框
- 轻点一下麦克风 = 保持连续识别，再点一次结束（适合说长句）
- 边说边实时上屏（可在键盘顶栏切换「实时上屏 开/关」）
- 按住后手指滑出按钮再松开 = 取消本次输入
- 双识别引擎：**豆包语音识别**（默认，需填 API Key）/ **苹果系统识别**（备用）
- 常用标点（，。？！）、退格（支持长按连删）、空格、换行
- 地球键切换输入法、收起键盘键
- 宿主 App 内置：权限向导、豆包配置、键盘添加步骤、试说测试

## 麦克风方案（为什么键盘里能直接录音）

iOS 的键盘扩展进程里 `AVAudioEngine` / `AVAudioSession` 录音会被系统限制（表现就是「麦克风启动失败」）。
本项目改用和 Hex 输入法同一个思路：在键盘里藏一个 1×1 pt 的 `WKWebView`，用 WebKit 的 `navigator.mediaDevices.getUserMedia` 录音——
WebKit 的媒体采集跑在独立进程，不受键盘扩展的麦克风限制，也就**不用跳转 App**。
网页里把音频降采样成 16kHz 单声道 Int16 PCM，base64 回传给原生代码，再喂给识别引擎。

> 方案参考开源项目 [stephancill/ios-keyboard-dictation](https://github.com/stephancill/ios-keyboard-dictation)（MIT License），`Keyboard/WebAudioCapture.swift` 基于它改写。

## 豆包语音识别配置（第 2 步）

1. 在火山引擎控制台开通「语音识别大模型」服务（豆包流式语音识别），拿到凭证：
   - **新版控制台**：创建并复制 **API Key**（`X-Api-Key`）
   - **旧版控制台**：复制 **APP ID** 和 **Access Token**（`X-Api-App-Key` + `X-Api-Access-Key`）
2. 打开「声写」App → 「第 2 步 · 豆包语音识别」：
   - 填 API Key（或 APP ID + Access Token）
   - 选 **Resource ID**，必须和开通的模型一致：
     - `volc.bigasr.sauc.duration` 豆包流式语音识别 1.0 · 小时版（默认）
     - `volc.bigasr.sauc.concurrent` 1.0 · 并发版
     - `volc.seedasr.sauc.duration` 2.0 · 小时版
     - `volc.seedasr.sauc.concurrent` 2.0 · 并发版
   - 点「**保存并发送到键盘**」
3. 切回任意输入框打开「声写键盘」，键盘会自动从剪贴板导入配置（顶部提示「已导入语音配置」）。

识别走火山引擎接口 `wss://openspeech.bytedance.com/api/v3/sauc/bigmodel_async`（双向流式优化版，开启二遍识别），凭证只保存在你的手机里。

## 安装（侧载）

1. 打开本仓库的 [Releases](../../releases) 页面，下载最新一次构建的 `VoiceKeys-unsigned.ipa`
2. 用 ESign / Sideloadly / AltStore 等工具，以你自己的 Apple ID 对 IPA 重签并安装到手机
   - 注：本 App 带有键盘扩展（App Extension），**不能**放进 LiveContainer 里运行，请正常安装
   - 免费 Apple ID 签名 7 天过期，到期需重新签名安装
3. 打开桌面上的「声写」App，依次授权 **麦克风** 和 **语音识别**，并按上面填好豆包配置
4. 打开系统 `设置 → 通用 → 键盘 → 键盘 → 添加新键盘…`，选择「声写键盘」
5. 点开「声写键盘」，打开 **允许完全访问**（键盘扩展的录音和联网都必须开启此项）
6. 在任意输入框长按左下角 🌐 切换到「声写键盘」，按住蓝色麦克风说话即可

## 常见问题

**提示「麦克风采集失败：failed: ...」？**
先确认「声写」App 里麦克风已授权、键盘的「允许完全访问」已打开；首次说话前先打开一次「声写」App。

**提示「豆包鉴权失败（HTTP 401/403）」或「握手失败」？**
检查 API Key / APP ID + Access Token 是否填对，以及 Resource ID 是否与开通的模型版本一致；改完在 App 里再点一次「保存并发送到键盘」。

**「实时上屏」是什么？**
开启时，识别过程中的文字会实时写入输入框并不断修正；个别 App 的输入框对连续删除/写入支持较差时，可以在键盘顶栏把它关掉，改为「识别完成后一次性上屏」。

**苹果系统识别还能用吗？**
能。在 App 的「识别引擎」里切到「苹果系统识别」即可（优先设备端离线识别，需授权语音识别）。

## 自行构建

仓库使用 [XcodeGen](https://github.com/yonaskolb/XcodeGen) 的 `project.yml` 生成 Xcode 工程，无需提交 `.xcodeproj`。

- 自动：向 `main` 分支推送后，GitHub Actions（`.github/workflows/build.yml`）会自动在 macOS runner 上编译、打包 `VoiceKeys-unsigned.ipa`、上传 artifact 并发布 Release；构建失败时会自动开 issue 贴上错误日志。
- 本地（需要 macOS + Xcode 15 或更高）：

```bash
brew install xcodegen
python3 design/make_icon.py
xcodegen generate
open VoiceKeys.xcodeproj   # 在 Xcode 里选自己的 Team 真机运行
```

## 目录结构

```
App/        宿主 App（SwiftUI：权限向导、豆包配置、试说）
Keyboard/   键盘扩展（UIInputViewController、WebAudioCapture 网页录音）
Shared/     豆包流式识别客户端（DoubaoASRClient）、gzip、苹果识别引擎（SpeechEngine）
Config/     Info.plist
design/     App 图标生成脚本（纯 Python 标准库，CI 里运行并生成 png）
.github/workflows/build.yml   自动构建未签名 IPA
project.yml XcodeGen 工程描述
```
