import Foundation
import AVFoundation
import Speech
import Combine
import UIKit

struct DoubaoResourceOption: Identifiable {
    let id: String
    let name: String
}

final class AppModel: ObservableObject {

    @Published var micGranted = false
    @Published var speechStatus: SFSpeechRecognizerAuthorizationStatus = .notDetermined
    @Published var testing = false
    @Published var testText = ""
    @Published var errorText = ""

    // 豆包语音识别配置（保存在宿主 App，点按钮后通过剪贴板发给键盘）
    @Published var engine = "doubao"
    @Published var doubaoAPIKey = ""
    @Published var doubaoAppKey = ""
    @Published var doubaoAccessKey = ""
    @Published var doubaoResourceId = "volc.bigasr.sauc.duration"
    @Published var configMessage = ""

    let resourceOptions: [DoubaoResourceOption] = [
        DoubaoResourceOption(id: "volc.bigasr.sauc.duration", name: "豆包流式语音识别 1.0 · 小时版"),
        DoubaoResourceOption(id: "volc.bigasr.sauc.concurrent", name: "豆包流式语音识别 1.0 · 并发版"),
        DoubaoResourceOption(id: "volc.seedasr.sauc.duration", name: "豆包流式语音识别 2.0 · 小时版"),
        DoubaoResourceOption(id: "volc.seedasr.sauc.concurrent", name: "豆包流式语音识别 2.0 · 并发版")
    ]

    private let appleEngine = SpeechEngine()

    var speechAuthorized: Bool {
        speechStatus == .authorized
    }

    var configSummary: String {
        let key = doubaoAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let app = doubaoAppKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let token = doubaoAccessKey.trimmingCharacters(in: .whitespacesAndNewlines)
        var text: String
        if !key.isEmpty {
            text = "已填 API Key（新版控制台）"
        } else if !app.isEmpty && !token.isEmpty {
            text = "已填 APP ID + Access Token（旧版控制台）"
        } else {
            return "尚未配置"
        }
        return text + " · " + shortResourceName(doubaoResourceId)
    }

    private func shortResourceName(_ id: String) -> String {
        switch id {
        case "volc.bigasr.sauc.duration": return "1.0 小时版"
        case "volc.bigasr.sauc.concurrent": return "1.0 并发版"
        case "volc.seedasr.sauc.duration": return "2.0 小时版"
        case "volc.seedasr.sauc.concurrent": return "2.0 并发版"
        default: return id
        }
    }

    init() {
        let d = UserDefaults.standard
        engine = d.string(forKey: "vk.engine") ?? "doubao"
        doubaoAPIKey = d.string(forKey: "vk.doubao.apiKey") ?? ""
        doubaoAppKey = d.string(forKey: "vk.doubao.appKey") ?? ""
        doubaoAccessKey = d.string(forKey: "vk.doubao.accessKey") ?? ""
        doubaoResourceId = d.string(forKey: "vk.doubao.resourceId") ?? "volc.bigasr.sauc.duration"

        appleEngine.onPhase = { [weak self] phase in
            if phase == .idle { self?.testing = false }
        }
        appleEngine.onPartial = { [weak self] text in
            self?.testText = text
        }
        appleEngine.onFinal = { [weak self] text in
            guard let self = self else { return }
            if !text.isEmpty { self.testText = text }
            self.testing = false
        }
        appleEngine.onError = { [weak self] message in
            self?.errorText = message
            self?.testing = false
        }
        refresh()
    }

    func refresh() {
        micGranted = AVAudioSession.sharedInstance().recordPermission == .granted
        speechStatus = SFSpeechRecognizer.authorizationStatus()
    }

    func requestMic() {
        AVAudioSession.sharedInstance().requestRecordPermission { [weak self] granted in
            DispatchQueue.main.async {
                self?.micGranted = granted
            }
        }
    }

    func requestSpeech() {
        SFSpeechRecognizer.requestAuthorization { [weak self] status in
            DispatchQueue.main.async {
                self?.speechStatus = status
            }
        }
    }

    func toggleTest() {
        errorText = ""
        if testing {
            appleEngine.stop()
        } else {
            testText = ""
            testing = true
            if !appleEngine.start(locale: Locale(identifier: "zh-CN")) {
                testing = false
            }
        }
    }

    func clearTest() {
        if testing { appleEngine.cancel() }
        testText = ""
        errorText = ""
        testing = false
    }

    /// 保存豆包配置，并通过系统剪贴板发送给键盘（键盘会以 VKCFG: 前缀自动导入）。
    func sendConfigToKeyboard() {
        let apiKey = doubaoAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let appKey = doubaoAppKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let accessKey = doubaoAccessKey.trimmingCharacters(in: .whitespacesAndNewlines)

        let d = UserDefaults.standard
        d.set(engine, forKey: "vk.engine")
        d.set(apiKey, forKey: "vk.doubao.apiKey")
        d.set(appKey, forKey: "vk.doubao.appKey")
        d.set(accessKey, forKey: "vk.doubao.accessKey")
        d.set(doubaoResourceId, forKey: "vk.doubao.resourceId")

        let dict: [String: String] = [
            "engine": engine,
            "apiKey": apiKey,
            "appKey": appKey,
            "accessKey": accessKey,
            "resourceId": doubaoResourceId
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: dict) else { return }
        UIPasteboard.general.string = "VKCFG:" + data.base64EncodedString()
        configMessage = "已发送。切回输入框打开「声写键盘」，键盘会自动导入配置（顶部出现“已导入语音配置”即成功）。"
    }
}
