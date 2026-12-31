import Foundation
import AVFoundation
import Speech

/// 录音 + 语音识别引擎。宿主 App 的「试说」和键盘扩展共用。
final class SpeechEngine {

    enum Phase: Equatable {
        case idle
        case listening
        case finishing
    }

    /// 是否优先使用设备端离线识别（设备支持离线中文模型时）。
    var preferOnDevice = true

    var onPhase: ((Phase) -> Void)?
    var onPartial: ((String) -> Void)?
    var onFinal: ((String) -> Void)?
    var onError: ((String) -> Void)?

    private(set) var phase: Phase = .idle

    private let audioEngine = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var tapInstalled = false
    private var token = 0
    private var latestText = ""
    private var fallbackWork: DispatchWorkItem?

    // MARK: - 权限

    static var speechAuthorizationStatus: SFSpeechRecognizerAuthorizationStatus {
        SFSpeechRecognizer.authorizationStatus()
    }

    static func requestSpeechAuthorization(_ completion: @escaping (SFSpeechRecognizerAuthorizationStatus) -> Void) {
        SFSpeechRecognizer.requestAuthorization(completion)
    }

    // MARK: - 控制

    /// 开始识别。返回 false 表示启动失败（错误信息已通过 onError 回调）。
    @discardableResult
    func start(locale: Locale) -> Bool {
        if phase != .idle { cancel() }
        latestText = ""

        switch AVAudioSession.sharedInstance().recordPermission {
        case .granted:
            break
        case .denied:
            onError?("麦克风权限被拒绝，请到「设置 → 声写」打开麦克风")
            return false
        case .undetermined:
            onError?("请先打开「声写」App，完成麦克风授权")
            return false
        @unknown default:
            break
        }

        guard SFSpeechRecognizer.authorizationStatus() == .authorized else {
            onError?("尚未授权语音识别，请先打开「声写」App 完成授权")
            return false
        }

        guard let recognizer = SFSpeechRecognizer(locale: locale) else {
            onError?("当前系统不支持该识别语言")
            return false
        }

        guard recognizer.isAvailable else {
            onError?("语音识别服务暂不可用，请稍后再试")
            return false
        }

        token += 1
        let myToken = token

        let req = SFSpeechAudioBufferRecognitionRequest()
        req.shouldReportPartialResults = true
        req.addsPunctuation = true
        if preferOnDevice && recognizer.supportsOnDeviceRecognition {
            req.requiresOnDeviceRecognition = true
        }
        request = req

        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.record, mode: .measurement, options: [.duckOthers])
            try session.setActive(true, options: .notifyOthersOnDeactivation)
        } catch {
            request = nil
            onError?("无法启用录音：\(error.localizedDescription)")
            return false
        }

        let input = audioEngine.inputNode
        let format = input.outputFormat(forBus: 0)
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, _ in
            self?.request?.append(buffer)
        }
        tapInstalled = true

        audioEngine.prepare()
        do {
            try audioEngine.start()
        } catch {
            teardownAudio()
            request = nil
            onError?("麦克风启动失败：\(error.localizedDescription)")
            return false
        }

        phase = .listening
        onPhase?(.listening)

        task = recognizer.recognitionTask(with: req) { [weak self] result, error in
            DispatchQueue.main.async {
                guard let self = self, myToken == self.token else { return }
                self.handle(result: result, error: error)
            }
        }
        return true
    }

    /// 结束说话，等待最终结果（会通过 onFinal 或 onError 回调）。
    func stop() {
        guard phase == .listening else { return }
        phase = .finishing
        onPhase?(.finishing)

        if audioEngine.isRunning { audioEngine.stop() }
        removeTapIfNeeded()
        request?.endAudio()

        let work = DispatchWorkItem { [weak self] in
            guard let self = self, self.phase == .finishing else { return }
            self.finish(text: self.latestText)
        }
        fallbackWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5, execute: work)
    }

    /// 取消本次识别，不再回调结果。
    func cancel() {
        fallbackWork?.cancel()
        fallbackWork = nil
        teardownAudio()
        request?.endAudio()
        task?.cancel()
        task = nil
        request = nil
        token += 1
        if phase != .idle {
            phase = .idle
            onPhase?(.idle)
        }
    }

    // MARK: - 内部

    private func handle(result: SFSpeechRecognitionResult?, error: Error?) {
        if let result = result {
            let text = result.bestTranscription.formattedString
            if !text.isEmpty || latestText.isEmpty {
                latestText = text
            }
            if result.isFinal {
                finish(text: latestText)
                return
            }
            if phase == .listening || phase == .finishing {
                onPartial?(latestText)
            }
        }

        if let error = error {
            guard phase == .listening || phase == .finishing else { return }
            if latestText.isEmpty {
                fail(error)
            } else {
                finish(text: latestText)
            }
        }
    }

    private func finish(text: String) {
        guard phase != .idle else { return }
        teardown()
        phase = .idle
        onPhase?(.idle)
        onFinal?(text)
    }

    private func fail(_ error: Error) {
        teardown()
        phase = .idle
        onPhase?(.idle)
        let ns = error as NSError
        if ns.domain == "kAFAssistantErrorDomain" && (ns.code == 1110 || ns.code == 203 || ns.code == 1101) {
            onError?("没有听到声音，请再试一次")
        } else {
            onError?("识别失败：\(error.localizedDescription)")
        }
    }

    private func teardown() {
        token += 1
        fallbackWork?.cancel()
        fallbackWork = nil
        if audioEngine.isRunning { audioEngine.stop() }
        removeTapIfNeeded()
        request?.endAudio()
        task?.cancel()
        task = nil
        request = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func teardownAudio() {
        if audioEngine.isRunning { audioEngine.stop() }
        removeTapIfNeeded()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func removeTapIfNeeded() {
        if tapInstalled {
            audioEngine.inputNode.removeTap(onBus: 0)
            tapInstalled = false
        }
    }
}
