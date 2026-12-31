import SwiftUI
import UIKit
import Combine
import AVFoundation
import Speech

struct ContentView: View {
    @StateObject private var model = AppModel()
    @Environment(\.openURL) private var openURL

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                permissionCard
                doubaoCard
                polishCard
                stepsCard
                testCard
            }
            .padding(18)
        }
        .background(Color(.systemGroupedBackground))
        .onAppear { model.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            model.refresh()
        }
    }

    // MARK: - 头部

    private var header: some View {
        HStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [
                                Color(red: 0.18, green: 0.42, blue: 1.0),
                                Color(red: 0.45, green: 0.30, blue: 1.0)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(width: 56, height: 56)
                Image(systemName: "mic.fill")
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundColor(.white)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("声写")
                    .font(.system(size: 28, weight: .bold))
                Text("语音键盘 · 按住说话，松开上屏")
                    .font(.subheadline)
                    .foregroundColor(.secondary)
            }
        }
        .padding(.top, 8)
    }

    // MARK: - 第 1 步 · 授权

    private var permissionCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("第 1 步 · 授权")
                .font(.headline)

            HStack(spacing: 10) {
                Image(systemName: model.micGranted ? "checkmark.circle.fill" : "circle")
                    .foregroundColor(model.micGranted ? .green : .secondary)
                Text("麦克风")
                Spacer()
                if model.micGranted {
                    Text("已授权")
                        .foregroundColor(.secondary)
                } else {
                    Button("授权") { model.requestMic() }
                        .buttonStyle(.borderedProminent)
                }
            }

            HStack(spacing: 10) {
                Image(systemName: model.speechAuthorized ? "checkmark.circle.fill" : "circle")
                    .foregroundColor(model.speechAuthorized ? .green : .secondary)
                Text("语音识别（苹果引擎备用）")
                Spacer()
                speechActionView
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    @ViewBuilder
    private var speechActionView: some View {
        switch model.speechStatus {
        case .authorized:
            Text("已授权")
                .foregroundColor(.secondary)
        case .notDetermined:
            Button("授权") { model.requestSpeech() }
                .buttonStyle(.borderedProminent)
        default:
            Button("去设置开启") {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    openURL(url)
                }
            }
            .buttonStyle(.bordered)
        }
    }

    // MARK: - 第 2 步 · 识别引擎与豆包配置

    private var doubaoCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("第 2 步 · 识别引擎")
                .font(.headline)
            Text("当前状态：\(model.configSummary)")
                .font(.footnote)
                .foregroundColor(.secondary)

            Picker("识别引擎", selection: $model.engine) {
                Text("豆包").tag("doubao")
                Text("本地 Whisper").tag("whisper")
                Text("苹果").tag("apple")
            }
            .pickerStyle(.segmented)

            if model.engine == "whisper" {
                Text("本地 Whisper：开源 whisper.cpp + Whisper Base 多语种模型（已打包在本 App 内，完全离线，不联网）。在键盘里用「本地」引擎时，键盘会把录音发到本 App 来转写，所以请先打开本 App 并留在后台不要上划关闭。")
                    .font(.footnote)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if model.engine == "doubao" {
                Text("新版控制台：填 API Key")
                    .font(.footnote)
                    .foregroundColor(.secondary)
                TextField("X-Api-Key", text: $model.doubaoAPIKey)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .textFieldStyle(.roundedBorder)

                Text("旧版控制台：填 APP ID + Access Token")
                    .font(.footnote)
                    .foregroundColor(.secondary)
                TextField("APP ID", text: $model.doubaoAppKey)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .textFieldStyle(.roundedBorder)
                SecureField("Access Token", text: $model.doubaoAccessKey)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .textFieldStyle(.roundedBorder)

                HStack {
                    Text("Resource ID")
                    Spacer()
                    Picker("Resource ID", selection: $model.doubaoResourceId) {
                        ForEach(model.resourceOptions) { item in
                            Text(item.name).tag(item.id)
                        }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                }
            }

            Button("保存并发送到键盘") { model.sendConfigToKeyboard() }
                .buttonStyle(.borderedProminent)

            if !model.configMessage.isEmpty {
                Text(model.configMessage)
                    .font(.footnote)
                    .foregroundColor(.green)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Text("键盘上方的蓝色横条左侧有「模型」按钮（豆包 / 本地 / 苹果），在键盘里也能直接切换引擎。改完引擎后记得点一次上面的按钮同步配置。")
                .font(.footnote)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    // MARK: - AI 润色

    private var polishCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("AI 润色")
                .font(.headline)

            Toggle("本地润色（去口头禅/重复词/补标点/中英空格）", isOn: $model.polishLocal)

            Toggle("大模型润色（OpenAI 兼容接口）", isOn: $model.polishLLM)

            if model.polishLLM {
                TextField("Base URL，如 https://ark.cn-beijing.volces.com/api/v3", text: $model.polishBaseURL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .textFieldStyle(.roundedBorder)
                SecureField("API Key", text: $model.polishAPIKey)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .textFieldStyle(.roundedBorder)
                TextField("模型名，如 deepseek-chat / doubao 模型 ID", text: $model.polishModel)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .textFieldStyle(.roundedBorder)
                Text("支持火山方舟（豆包）、DeepSeek、通义、Kimi 等所有 OpenAI 兼容 /chat/completions 接口。说话结束上屏后，键盘会把识别结果发给模型润色再替换；失败自动保留本地润色结果。")
                    .font(.footnote)
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Text("改完点第 2 步的「保存并发送到键盘」一起生效。")
                .font(.footnote)
                .foregroundColor(.secondary)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    // MARK: - 第 3 步 · 添加键盘

    private var stepsCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("第 3 步 · 添加键盘")
                .font(.headline)
            stepRow(1, "打开系统「设置 → 通用 → 键盘 → 键盘」")
            stepRow(2, "点「添加新键盘…」，选择「声写键盘」")
            stepRow(3, "点开「声写键盘」，打开「允许完全访问」")
            stepRow(4, "在任意输入框长按左下角 🌐 切换到声写键盘")

            Divider()
                .padding(.vertical, 2)

            Text("用法")
                .font(.subheadline)
                .bold()
            tipRow("按住蓝色横条说话，松手发送；手指上滑出横条再松手 = 取消")
            tipRow("轻点一下横条 = 锁定连续说，再点一下结束")
            tipRow("键盘最上面一排左右滑动 = 移动输入框光标")
            tipRow("横条左侧「模型」按钮可在 豆包 / 本地 / 苹果 之间切换")
            tipRow("「实时上屏 开」时边识别边写入输入框，可随时点它切换")
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func stepRow(_ number: Int, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text("\(number)")
                .font(.system(size: 13, weight: .bold))
                .foregroundColor(.white)
                .frame(width: 22, height: 22)
                .background(Circle().fill(Color.accentColor))
            Text(text)
                .font(.system(size: 15))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func tipRow(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text("·")
                .font(.system(size: 15, weight: .bold))
                .foregroundColor(.secondary)
                .frame(width: 22)
            Text(text)
                .font(.system(size: 15))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - 第 4 步 · 试说（苹果引擎）

    private var testCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("第 4 步 · 试说一句（苹果系统识别）")
                .font(.headline)

            Text(model.testText.isEmpty ? "点下方按钮说一句话，识别结果会显示在这里" : model.testText)
                .font(.system(size: 17))
                .foregroundColor(model.testText.isEmpty ? .secondary : .primary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(Color(.tertiarySystemGroupedBackground))
                .clipShape(RoundedRectangle(cornerRadius: 10))

            if !model.errorText.isEmpty {
                Text(model.errorText)
                    .font(.footnote)
                    .foregroundColor(.red)
            }

            HStack(spacing: 12) {
                Button {
                    model.toggleTest()
                } label: {
                    Label(
                        model.testing ? "停止并识别" : "开始试说",
                        systemImage: model.testing ? "stop.circle.fill" : "mic.circle.fill"
                    )
                    .font(.system(size: 17, weight: .semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                }
                .buttonStyle(.borderedProminent)

                Button("清空") {
                    model.clearTest()
                }
                .buttonStyle(.bordered)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}
