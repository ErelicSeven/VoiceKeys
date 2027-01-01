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

    // 识别引擎：doubao / whisper / apple（whisper = 本地模型）
    @Published var engine = "doubao"
    // 豆包语音识别配置（保存在宿主 App，点按钮后通过剪贴板发给键盘）
    @Published var doubaoAPIKey = ""
    @Published var doubaoAppKey = ""
    @Published var doubaoAccessKey = ""
    @Published var doubaoResourceId = "volc.bigasr.sauc.duration"
    // AI 润色
    @Published var polishLocal = true
    @Published var polishLLM = false
    @Published var polishBaseURL = ""
    @Published var polishAPIKey = ""
    @Published var polishModel = ""
    // 用户词库（热词）：每行/逗号/顿号/空格分隔
    @Published var hotwords = ""
    @Published var hotwordFix = true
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

    var hotwordCount: Int {
        HotwordCorrector.parse(hotwords).count
    }

    var engineName: String {
        switch engine {
        case "whisper": return "本地模型 SenseVoice"
        case "apple": return "苹果系统识别"
        default: return "豆包语音识别"
        }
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
            text = "尚未配置豆包"
        }
        return text + " · " + shortResourceName(doubaoResourceId) + " · 引擎：" + engineName + " · 词库 \(hotwordCount) 词"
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
        if d.object(forKey: "vk.polishLocal") != nil {
            polishLocal = d.bool(forKey: "vk.polishLocal")
        }
        polishLLM = d.bool(forKey: "vk.polishLLM")
        polishBaseURL = d.string(forKey: "vk.polishBaseURL") ?? ""
        polishAPIKey = d.string(forKey: "vk.polishAPIKey") ?? ""
        polishModel = d.string(forKey: "vk.polishModel") ?? ""
        hotwords = d.string(forKey: "vk.hotwords") ?? ""
        if d.object(forKey: "vk.hotwordFix") != nil {
            hotwordFix = d.bool(forKey: "vk.hotwordFix")
        }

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

    // MARK: - 用户词库

    /// 把导入的词库文本合并进现有词库（去重）。
    func mergeHotwords(_ text: String) {
        let existing = HotwordCorrector.parse(hotwords)
        let incoming = HotwordCorrector.parse(text)
        var seen = Set(existing)
        var merged = existing
        for w in incoming where !seen.contains(w) {
            seen.insert(w)
            merged.append(w)
        }
        hotwords = merged.joined(separator: "\n")
    }

    func clearHotwords() {
        hotwords = ""
    }

    /// 保存配置（豆包 / 润色 / 引擎 / 词库），并通过系统剪贴板发送给键盘（键盘会以 VKCFG: 前缀自动导入）。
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
        d.set(polishLocal, forKey: "vk.polishLocal")
        d.set(polishLLM, forKey: "vk.polishLLM")
        d.set(polishBaseURL, forKey: "vk.polishBaseURL")
        d.set(polishAPIKey, forKey: "vk.polishAPIKey")
        d.set(polishModel, forKey: "vk.polishModel")
        d.set(hotwords, forKey: "vk.hotwords")
        d.set(hotwordFix, forKey: "vk.hotwordFix")

        let dict: [String: String] = [
            "engine": engine,
            "apiKey": apiKey,
            "appKey": appKey,
            "accessKey": accessKey,
            "resourceId": doubaoResourceId,
            "polishLocal": polishLocal ? "1" : "0",
            "polishLLM": polishLLM ? "1" : "0",
            "polishBaseURL": polishBaseURL.trimmingCharacters(in: .whitespacesAndNewlines),
            "polishAPIKey": polishAPIKey.trimmingCharacters(in: .whitespacesAndNewlines),
            "polishModel": polishModel.trimmingCharacters(in: .whitespacesAndNewlines),
            "hotwords": hotwords,
            "hotwordFix": hotwordFix ? "1" : "0"
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: dict) else { return }
        UIPasteboard.general.string = "VKCFG:" + data.base64EncodedString()
        configMessage = "已发送。切回输入框打开「声写键盘」，键盘会自动导入配置（顶部出现“已导入语音配置”即成功）。"
    }
}
