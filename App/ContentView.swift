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

    // MARK: - 授权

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
                Text("语音识别")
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

    // MARK: - 添加键盘

    private var stepsCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("第 2 步 · 添加键盘")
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
            tipRow("按住蓝色麦克风说话，松开即上屏")
            tipRow("轻点一下麦克风可连续说，再点一次结束")
            tipRow("按住后手指滑出按钮再松开，可取消本次输入")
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

    // MARK: - 试说

    private var testCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("第 3 步 · 试说一句")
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
