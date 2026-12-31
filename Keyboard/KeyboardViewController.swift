import UIKit
import AVFoundation
import Speech

@objc(KeyboardViewController)
final class KeyboardViewController: UIInputViewController {

    // MARK: - 状态

    private enum Mode {
        case idle, held, latched
    }

    private enum EngineKind: String {
        case doubao, whisper, apple
    }

    // 录音（WKWebView + getUserMedia）与识别
    private let capture = WebAudioCapture()
    private var asrClient: DoubaoASRClient?
    private var speechRequest: SFSpeechAudioBufferRecognitionRequest?
    private var speechTask: SFSpeechRecognitionTask?
    private let pcmFormat = AVAudioFormat(
        commonFormat: .pcmFormatInt16, sampleRate: WebAudioCapture.sampleRate, channels: 1, interleaved: true
    )!

    private var mode: Mode = .idle
    private var downTime: TimeInterval = 0
    private var utteranceActive = false      // 一次「说话」从按下到最终结果
    private var awaitingFinal = false        // 已松手，等最终识别结果
    private var lastPartialText = ""
    private var liveInserted = ""
    private var doubaoBuffer = Data()
    private var whisperPCM = Data()
    private var capturedBytes = 0
    private var deleteTimer: Timer?
    private var appleFallback: DispatchWorkItem?
    private var statusClearWork: DispatchWorkItem?

    // AI 润色后替换用
    private var lastCommittedText = ""
    private var committedToken = 0
    // 顶栏左右滑动移光标
    private var cursorPanPoints: CGFloat = 0
    private var cursorPanApplied: Int = 0

    private let defaults = UserDefaults.standard

    /// 是否边识别边往输入框里上屏
    private var liveInsert: Bool {
        get {
            if defaults.object(forKey: "vk.liveInsert") == nil { return true }
            return defaults.bool(forKey: "vk.liveInsert")
        }
        set { defaults.set(newValue, forKey: "vk.liveInsert") }
    }

    /// 苹果系统识别 / 本地 Whisper 的语言：false = 中文，true = 英文
    private var englishMode: Bool {
        get { defaults.bool(forKey: "vk.english") }
        set { defaults.set(newValue, forKey: "vk.english") }
    }

    private var engineKind: EngineKind {
        let raw = defaults.string(forKey: "vk.engine") ?? EngineKind.doubao.rawValue
        return EngineKind(rawValue: raw) ?? .doubao
    }

    private var doubaoConfig: DoubaoConfig {
        DoubaoConfig(
            apiKey: defaults.string(forKey: "vk.doubao.apiKey") ?? "",
            appKey: defaults.string(forKey: "vk.doubao.appKey") ?? "",
            accessKey: defaults.string(forKey: "vk.doubao.accessKey") ?? "",
            resourceId: defaults.string(forKey: "vk.doubao.resourceId") ?? "volc.bigasr.sauc.duration"
        )
    }

    private var polishLocalEnabled: Bool {
        if defaults.object(forKey: "vk.polishLocal") == nil { return true }
        return defaults.bool(forKey: "vk.polishLocal")
    }

    private var polishConfig: PolishConfig {
        PolishConfig(
            llmEnabled: defaults.bool(forKey: "vk.polishLLM"),
            baseURL: defaults.string(forKey: "vk.polishBaseURL") ?? "",
            apiKey: defaults.string(forKey: "vk.polishAPIKey") ?? "",
            model: defaults.string(forKey: "vk.polishModel") ?? ""
        )
    }

    private let puncts = ["，", "。", "？", "！"]
    private let doubaoPacketBytes = 6400   // 200ms @ 16kHz/16bit 单声道
    private let maxUtteranceBytes = 16000 * 2 * 55
    private let maxWhisperBytes = 16000 * 2 * 30

    // MARK: - 界面控件

    private let statusLabel = UILabel()
    private let modelButton = UIButton(type: .system)
    private let talkButton = TalkButton()
    private let liveButton = UIButton(type: .system)
    private let langButton = UIButton(type: .system)
    private let deleteButton = UIButton(type: .system)
    private var heightConstraint: NSLayoutConstraint?

    // MARK: - 生命周期

    override func viewDidLoad() {
        super.viewDidLoad()
        buildUI()
        bindCapture()
        refreshUI()
        importConfigIfNeeded()
        capture.attach(to: view)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updateHeightIfNeeded()
    }

    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        updateHeightIfNeeded()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        // 键盘每次弹出都尝试从剪贴板导入配置（宿主 App 点「保存并发送到键盘」后，键盘不一定会重新 viewDidLoad）
        importConfigIfNeeded()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        deleteTimer?.invalidate()
        deleteTimer = nil
        if utteranceActive || awaitingFinal || mode != .idle {
            abortUtterance(message: "")
        }
    }

    private func updateHeightIfNeeded() {
        guard let hc = heightConstraint else { return }
        // 内容固定需要 216pt；底部安全区（Home 指示条/系统底栏）按实际加上
        let target = 216 + view.safeAreaInsets.bottom
        if abs(hc.constant - target) > 0.5 {
            hc.constant = target
        }
    }

    // MARK: - 顶部状态提示（临时显示，几秒后自动消失）

    private func clearStatus() {
        statusClearWork?.cancel()
        statusClearWork = nil
        statusLabel.text = ""
    }

    /// 录音/识别过程中的状态，持续显示直到主动清除
    private func setActiveStatus(_ text: String) {
        statusClearWork?.cancel()
        statusClearWork = nil
        statusLabel.text = text
    }

    /// 临时提示，hold 秒后自动消失
    private func showStatus(_ message: String, hold: TimeInterval = 1.8) {
        statusClearWork?.cancel()
        statusLabel.text = message
        let work = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            if self.mode == .idle && !self.utteranceActive && !self.awaitingFinal {
                self.statusLabel.text = ""
            }
        }
        statusClearWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + hold, execute: work)
    }

    // MARK: - 界面

    private func buildUI() {
        let height = view.heightAnchor.constraint(equalToConstant: 216)
        height.priority = UILayoutPriority(999)
        height.isActive = true
        heightConstraint = height

        // 透明背景，透出系统键盘容器自己的圆角材质（iOS 26 是圆角玻璃底板）
        view.backgroundColor = .clear
        view.isOpaque = false

        // 顶栏：模型切换 + 光标滑动区 + 实时上屏开关 + 收起
        // 整排（除按钮外）左右滑动 = 移动输入框光标
        let topPad = UIView()
        topPad.heightAnchor.constraint(equalToConstant: 30).isActive = true
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handleCursorPan(_:)))
        pan.delegate = self
        pan.maximumNumberOfTouches = 1
        pan.cancelsTouchesInView = false
        topPad.addGestureRecognizer(pan)

        modelButton.titleLabel?.font = .systemFont(ofSize: 12, weight: .semibold)
        modelButton.setTitleColor(.systemBlue, for: .normal)
        modelButton.backgroundColor = .kbKey
        modelButton.layer.cornerRadius = 12
        modelButton.layer.shadowColor = UIColor.black.cgColor
        modelButton.layer.shadowOpacity = 0.10
        modelButton.layer.shadowOffset = CGSize(width: 0, height: 1)
        modelButton.layer.shadowRadius = 0
        modelButton.addTarget(self, action: #selector(cycleEngine), for: .touchUpInside)
        modelButton.accessibilityLabel = "切换识别模型"

        // 中间整块都是光标滑动区，状态文字只是浮在中间、平时为空
        let padArea = UIView()
        padArea.backgroundColor = .clear
        padArea.translatesAutoresizingMaskIntoConstraints = false

        statusLabel.font = .systemFont(ofSize: 12, weight: .medium)
        statusLabel.textColor = .secondaryLabel
        statusLabel.textAlignment = .center
        statusLabel.adjustsFontSizeToFitWidth = true
        statusLabel.minimumScaleFactor = 0.7
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        padArea.addSubview(statusLabel)
        NSLayoutConstraint.activate([
            statusLabel.leadingAnchor.constraint(equalTo: padArea.leadingAnchor, constant: 2),
            statusLabel.trailingAnchor.constraint(equalTo: padArea.trailingAnchor, constant: -2),
            statusLabel.centerYAnchor.constraint(equalTo: padArea.centerYAnchor),
        ])

        liveButton.setImage(
            UIImage(systemName: "text.insert", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)),
            for: .normal
        )
        liveButton.layer.cornerRadius = 8
        liveButton.addTarget(self, action: #selector(toggleLive), for: .touchUpInside)
        liveButton.accessibilityLabel = "实时上屏"

        let hideButton = UIButton(type: .system)
        hideButton.setImage(UIImage(systemName: "chevron.down"), for: .normal)
        hideButton.tintColor = .label
        hideButton.accessibilityLabel = "收起键盘"
        hideButton.addTarget(self, action: #selector(handleHide), for: .touchUpInside)

        let topStack = UIStackView(arrangedSubviews: [modelButton, padArea, liveButton, hideButton])
        topStack.axis = .horizontal
        topStack.alignment = .fill
        topStack.spacing = 4
        topStack.translatesAutoresizingMaskIntoConstraints = false
        topPad.addSubview(topStack)
        NSLayoutConstraint.activate([
            topStack.leadingAnchor.constraint(equalTo: topPad.leadingAnchor),
            topStack.trailingAnchor.constraint(equalTo: topPad.trailingAnchor),
            topStack.topAnchor.constraint(equalTo: topPad.topAnchor),
            topStack.bottomAnchor.constraint(equalTo: topPad.bottomAnchor),
            modelButton.widthAnchor.constraint(equalToConstant: 54),
            liveButton.widthAnchor.constraint(equalToConstant: 30),
            hideButton.widthAnchor.constraint(equalToConstant: 28),
        ])

        // 说话横条（按住 → 声波；上滑 → 取消；松手 → 发送），高 82pt
        talkButton.heightAnchor.constraint(equalToConstant: 82).isActive = true
        talkButton.addTarget(self, action: #selector(talkDown), for: .touchDown)
        talkButton.addTarget(self, action: #selector(talkUpInside), for: .touchUpInside)
        talkButton.addTarget(self, action: #selector(talkUpOutside), for: .touchUpOutside)
        talkButton.addTarget(self, action: #selector(talkCancelled), for: .touchCancel)
        talkButton.onCancelZoneChange = { [weak self] cancelling in
            self?.cancelZoneChanged(cancelling)
        }

        // 标点 + 退格
        var toolViews: [UIView] = []
        for (index, punct) in puncts.enumerated() {
            let button = makeKeyButton(punct)
            button.tag = index
            button.addTarget(self, action: #selector(punctTapped(_:)), for: .touchUpInside)
            toolViews.append(button)
        }
        deleteButton.setImage(UIImage(systemName: "delete.left"), for: .normal)
        deleteButton.tintColor = .kbKeyText
        applyCardStyle(deleteButton, radius: 8)
        deleteButton.addTarget(self, action: #selector(deleteDown), for: .touchDown)
        deleteButton.addTarget(self, action: #selector(deleteUp), for: [.touchUpInside, .touchUpOutside, .touchCancel])
        toolViews.append(deleteButton)

        let toolsRow = UIStackView(arrangedSubviews: toolViews)
        toolsRow.axis = .horizontal
        toolsRow.spacing = 5
        toolsRow.distribution = .fillEqually
        toolsRow.heightAnchor.constraint(equalToConstant: 36).isActive = true

        // 底栏：中英切换 / 空格 / 换行
        langButton.addTarget(self, action: #selector(toggleLanguage), for: .touchUpInside)

        let spaceButton = makeKeyButton("空格")
        spaceButton.addTarget(self, action: #selector(spaceTapped), for: .touchUpInside)

        let returnButton = makeKeyButton("换行")
        returnButton.addTarget(self, action: #selector(returnTapped), for: .touchUpInside)

        let bottomRow = UIStackView(arrangedSubviews: [langButton, spaceButton, returnButton])
        bottomRow.axis = .horizontal
        bottomRow.spacing = 5
        bottomRow.distribution = .fill
        bottomRow.heightAnchor.constraint(equalToConstant: 44).isActive = true
        spaceButton.widthAnchor.constraint(equalTo: langButton.widthAnchor, multiplier: 2.5).isActive = true
        returnButton.widthAnchor.constraint(equalTo: langButton.widthAnchor, multiplier: 1.35).isActive = true

        // 根布局（顶部对齐，底部留白由透明背景透出系统材质）
        let root = UIStackView(arrangedSubviews: [topPad, talkButton, toolsRow, bottomRow])
        root.axis = .vertical
        root.spacing = 6
        root.setCustomSpacing(2, after: topPad)
        root.setCustomSpacing(8, after: talkButton)
        root.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(root)
        NSLayoutConstraint.activate([
            root.topAnchor.constraint(equalTo: view.topAnchor, constant: 4),
            root.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 8),
            root.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -8),
            root.bottomAnchor.constraint(lessThanOrEqualTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -2),
        ])
    }

    private func applyCardStyle(_ target: UIView, radius: CGFloat) {
        target.backgroundColor = .kbKey
        target.layer.cornerRadius = radius
        target.layer.shadowColor = UIColor.black.cgColor
        target.layer.shadowOpacity = 0.14
        target.layer.shadowOffset = CGSize(width: 0, height: 1)
        target.layer.shadowRadius = 0
    }

    private func makeKeyButton(_ title: String) -> UIButton {
        let button = UIButton(type: .system)
        button.setTitle(title, for: .normal)
        button.titleLabel?.font = .systemFont(ofSize: 18, weight: .regular)
        button.setTitleColor(.kbKeyText, for: .normal)
        applyCardStyle(button, radius: 8)
        return button
    }

    private func refreshModelButton() {
        switch engineKind {
        case .doubao: modelButton.setTitle("豆包", for: .normal)
        case .whisper: modelButton.setTitle("本地", for: .normal)
        case .apple: modelButton.setTitle("苹果", for: .normal)
        }
    }

    private func refreshLiveButton() {
        let on = liveInsert
        liveButton.tintColor = on ? .systemBlue : .secondaryLabel
        liveButton.backgroundColor = on ? UIColor.systemBlue.withAlphaComponent(0.16) : .kbKey
    }

    private func refreshUI() {
        clearStatus()
        talkButton.apply(.idle)
        refreshModelButton()
        refreshLiveButton()
        langButton.setTitle(englishMode ? "EN" : "中", for: .normal)
        langButton.titleLabel?.font = .systemFont(ofSize: 16, weight: .semibold)
        langButton.setTitleColor(.systemBlue, for: .normal)
        applyCardStyle(langButton, radius: 8)
    }

    // MARK: - 配置导入（宿主 App 通过剪贴板发送 VKCFG:... 配置）

    private func importConfigIfNeeded() {
        guard hasFullAccess else { return }
        guard let raw = UIPasteboard.general.string, raw.hasPrefix("VKCFG:") else { return }
        if defaults.string(forKey: "vk.lastImport") == raw { return }
        let b64 = String(raw.dropFirst("VKCFG:".count))
        guard let data = Data(base64Encoded: b64),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return }
        if let v = obj["engine"] as? String, !v.isEmpty { defaults.set(v, forKey: "vk.engine") }
        if let v = obj["apiKey"] as? String { defaults.set(v, forKey: "vk.doubao.apiKey") }
        if let v = obj["appKey"] as? String { defaults.set(v, forKey: "vk.doubao.appKey") }
        if let v = obj["accessKey"] as? String { defaults.set(v, forKey: "vk.doubao.accessKey") }
        if let v = obj["resourceId"] as? String, !v.isEmpty { defaults.set(v, forKey: "vk.doubao.resourceId") }
        if let v = obj["polishLocal"] as? String { defaults.set(v == "1", forKey: "vk.polishLocal") }
        if let v = obj["polishLLM"] as? String { defaults.set(v == "1", forKey: "vk.polishLLM") }
        if let v = obj["polishBaseURL"] as? String { defaults.set(v, forKey: "vk.polishBaseURL") }
        if let v = obj["polishAPIKey"] as? String { defaults.set(v, forKey: "vk.polishAPIKey") }
        if let v = obj["polishModel"] as? String { defaults.set(v, forKey: "vk.polishModel") }
        defaults.set(raw, forKey: "vk.lastImport")
        refreshModelButton()
        if mode == .idle && !utteranceActive {
            showStatus("已导入语音配置")
        }
    }

    // MARK: - 录音回调

    private func bindCapture() {
        capture.onReady = { [weak self] in
            guard let self = self else { return }
            if self.mode == .idle && !self.utteranceActive && self.statusLabel.text == "语音引擎准备中…" {
                self.clearStatus()
            }
        }
        capture.onStarted = { [weak self] in
            guard let self = self else { return }
            if self.utteranceActive && self.mode == .latched {
                self.setActiveStatus("正在聆听… 再点一下结束")
            }
        }
        capture.onAudio = { [weak self] data, rms in
            self?.talkButton.setLevel(rms)
            self?.handleAudio(data, rms: rms)
        }
        capture.onEnded = { [weak self] reason in
            self?.captureEnded(reason)
        }
    }

    private func handleAudio(_ data: Data, rms: Float) {
        guard utteranceActive else { return }
        capturedBytes += data.count
        if capturedBytes > maxUtteranceBytes {
            stopAndCommit()
            return
        }
        switch engineKind {
        case .doubao:
            doubaoBuffer.append(data)
            while doubaoBuffer.count >= doubaoPacketBytes {
                let chunk = Data(doubaoBuffer.prefix(doubaoPacketBytes))
                doubaoBuffer.removeFirst(doubaoPacketBytes)
                asrClient?.sendAudio(chunk)
            }
        case .apple:
            appendAppleAudio(data)
        case .whisper:
            whisperPCM.append(data)
            if whisperPCM.count > maxWhisperBytes {
                stopAndCommit()
            }
        }
    }

    private func appendAppleAudio(_ data: Data) {
        guard let request = speechRequest else { return }
        let frames = AVAudioFrameCount(data.count / 2)
        guard frames > 0, let buffer = AVAudioPCMBuffer(pcmFormat: pcmFormat, frameCapacity: frames) else { return }
        buffer.frameLength = frames
        data.withUnsafeBytes { raw in
            if let base = raw.bindMemory(to: Int16.self).baseAddress, let dst = buffer.int16ChannelData?[0] {
                dst.update(from: base, count: Int(frames))
            }
        }
        request.append(buffer)
    }

    // MARK: - 识别开始 / 结束

    private func beginUtterance() {
        // 按下时再试一次导入，确保刚在 App 里发送的配置立刻生效
        importConfigIfNeeded()
        guard hasFullAccess else {
            abortUtterance(message: "请到 设置 → 通用 → 键盘 → 声写键盘 打开「允许完全访问」")
            return
        }
        if AVAudioSession.sharedInstance().recordPermission != .granted {
            abortUtterance(message: "请先打开「声写」App，完成麦克风授权")
            return
        }
        guard capture.isReady else {
            abortUtterance(message: "语音引擎还在准备，请稍后再按一次")
            return
        }

        let kind = engineKind

        // 清理上一轮残留，并让上一轮未完成的 AI 润色失效
        committedToken += 1
        lastCommittedText = ""
        asrClient?.cancel()
        asrClient = nil
        speechTask?.cancel()
        speechTask = nil
        speechRequest = nil
        doubaoBuffer.removeAll()
        whisperPCM.removeAll()
        capturedBytes = 0
        lastPartialText = ""
        liveInserted = ""
        appleFallback?.cancel()
        appleFallback = nil

        switch kind {
        case .doubao:
            let cfg = doubaoConfig
            guard cfg.isValid else {
                abortUtterance(message: "先在「声写」App 填豆包 API Key，点「保存并发送到键盘」")
                return
            }
            let client = DoubaoASRClient(config: cfg)
            client.onPartial = { [weak self] text in self?.handlePartial(text) }
            client.onFinal = { [weak self] text in self?.finishWithText(text) }
            client.onError = { [weak self] message in self?.failUtterance(message) }
            asrClient = client
        case .apple:
            guard SFSpeechRecognizer.authorizationStatus() == .authorized else {
                abortUtterance(message: "尚未授权语音识别，请先打开「声写」App 完成授权")
                return
            }
            let locale = Locale(identifier: englishMode ? "en-US" : "zh-CN")
            guard let recognizer = SFSpeechRecognizer(locale: locale), recognizer.isAvailable else {
                abortUtterance(message: "系统语音识别暂不可用")
                return
            }
            let request = SFSpeechAudioBufferRecognitionRequest()
            request.shouldReportPartialResults = true
            request.addsPunctuation = true
            if recognizer.supportsOnDeviceRecognition {
                request.requiresOnDeviceRecognition = true
            }
            speechRequest = request
            speechTask = recognizer.recognitionTask(with: request) { [weak self] result, error in
                DispatchQueue.main.async {
                    self?.handleApple(result: result, error: error)
                }
            }
        case .whisper:
            break
        }

        utteranceActive = true
        let started = capture.start()
        if kind == .doubao {
            asrClient?.start()
        }
        if started {
            talkButton.apply(.listening)
            setActiveStatus("松开 发送 · 上滑 取消")
        } else {
            abortUtterance(message: "语音引擎还没准备好，请稍后再按")
        }
    }

    private func stopAndCommit() {
        guard utteranceActive else { return }
        mode = .idle
        awaitingFinal = true
        talkButton.apply(.finishing)
        setActiveStatus("识别中…")
        if capture.isCapturing {
            capture.stop()   // 同步触发 captureEnded("stopped")
        } else {
            captureEnded("stopped")
        }
    }

    private func captureEnded(_ reason: String) {
        guard utteranceActive else { return }
        if reason == "stopped" {
            switch engineKind {
            case .doubao:
                let rest = doubaoBuffer
                doubaoBuffer.removeAll()
                asrClient?.finish(lastPcm: rest)
            case .apple:
                speechRequest?.endAudio()
                let work = DispatchWorkItem { [weak self] in
                    guard let self = self, self.utteranceActive else { return }
                    self.finishWithText(self.lastPartialText)
                }
                appleFallback?.cancel()
                appleFallback = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 3.0, execute: work)
            case .whisper:
                let pcm = whisperPCM
                whisperPCM.removeAll()
                guard !pcm.isEmpty else {
                    failUtterance("没听到声音，请再试一次")
                    return
                }
                let lang = englishMode ? "en" : "zh"
                LocalWhisperClient.transcribe(pcm: pcm, language: lang) { [weak self] result in
                    guard let self = self, self.utteranceActive else { return }
                    switch result {
                    case .success(let text):
                        self.finishWithText(text)
                    case .failure:
                        self.failUtterance("本地 Whisper 不可用：请先打开「声写」App 并留在后台，再试一次")
                    }
                }
            }
        } else if !lastPartialText.isEmpty {
            finishWithText(lastPartialText)
            showStatus("采集中断，已上屏已识别部分", hold: 2.5)
        } else {
            failUtterance("麦克风采集失败：\(reason)")
        }
    }

    private func handlePartial(_ text: String) {
        guard utteranceActive else { return }
        lastPartialText = text
        if liveInsert {
            replaceLive(with: text)
        }
    }

    private func handleApple(result: SFSpeechRecognitionResult?, error: Error?) {
        guard utteranceActive else { return }
        if let result = result {
            handlePartial(result.bestTranscription.formattedString)
            if result.isFinal {
                finishWithText(lastPartialText)
            }
            return
        }
        if let error = error {
            let ns = error as NSError
            if !lastPartialText.isEmpty {
                finishWithText(lastPartialText)
            } else if ns.domain == "kAFAssistantErrorDomain" && (ns.code == 1110 || ns.code == 203 || ns.code == 1101) {
                failUtterance("没有听到声音，请再试一次")
            } else {
                failUtterance("系统识别失败：\(error.localizedDescription)")
            }
        }
    }

    private func finishWithText(_ text: String) {
        guard utteranceActive else { return }
        let raw = text
        let finalText = (polishLocalEnabled && !raw.isEmpty) ? TextPolisher.localPolish(raw) : raw

        if liveInsert {
            replaceLive(with: finalText)
        } else if !finalText.isEmpty {
            textDocumentProxy.insertText(finalText)
        }
        lastPartialText = text
        utteranceActive = false
        awaitingFinal = false
        mode = .idle
        appleFallback?.cancel()
        appleFallback = nil
        asrClient = nil
        speechTask = nil
        speechRequest = nil
        doubaoBuffer.removeAll()
        whisperPCM.removeAll()
        liveInserted = ""

        lastCommittedText = finalText
        committedToken += 1
        let myToken = committedToken

        talkButton.apply(.idle)

        if raw.isEmpty {
            showStatus("没听清，再说一次")
            return
        }
        clearStatus()

        // 大模型润色（可选）：上屏后用润色结果替换刚写入的文本
        let cfg = polishConfig
        if cfg.isValid && !finalText.isEmpty {
            setActiveStatus("AI 润色中…")
            TextPolisher.llmPolish(raw, config: cfg) { [weak self] polished in
                guard let self = self, myToken == self.committedToken else { return }
                if let polished = polished, !polished.isEmpty, polished != self.lastCommittedText {
                    self.replaceLastCommitted(with: polished)
                }
                if self.mode == .idle && !self.utteranceActive {
                    self.clearStatus()
                }
            }
        }
    }

    private func failUtterance(_ message: String) {
        abortUtterance(message: message)
    }

    private func abortUtterance(message: String) {
        utteranceActive = false
        awaitingFinal = false
        mode = .idle
        appleFallback?.cancel()
        appleFallback = nil
        asrClient?.cancel()
        asrClient = nil
        speechTask?.cancel()
        speechTask = nil
        speechRequest = nil
        if capture.isCapturing {
            capture.stop()
        }
        removeLiveInserted()
        liveInserted = ""
        doubaoBuffer.removeAll()
        whisperPCM.removeAll()
        talkButton.apply(.idle)
        if message.isEmpty {
            clearStatus()
        } else {
            showStatus(message, hold: 3.0)
        }
    }

    /// 把输入框里「上一次实时上屏的临时文字」替换成新的文字（只改变化的尾巴，减少闪烁）。
    private func replaceLive(with text: String) {
        if text == liveInserted { return }
        let old = liveInserted
        let common = old.commonPrefix(with: text).count
        let deleteCount = old.count - common
        if deleteCount > 0 {
            for _ in 0..<deleteCount {
                textDocumentProxy.deleteBackward()
            }
        }
        let suffix = String(text.dropFirst(common))
        if !suffix.isEmpty {
            textDocumentProxy.insertText(suffix)
        }
        liveInserted = text
    }

    private func removeLiveInserted() {
        guard !liveInserted.isEmpty else { return }
        let proxy = textDocumentProxy
        for _ in 0..<liveInserted.count {
            proxy.deleteBackward()
        }
    }

    /// AI 润色完成后，把刚上屏的文本替换成润色后的版本。
    private func replaceLastCommitted(with newText: String) {
        let old = lastCommittedText
        guard !old.isEmpty else {
            textDocumentProxy.insertText(newText)
            lastCommittedText = newText
            return
        }
        guard old != newText else { return }
        for _ in 0..<old.count {
            textDocumentProxy.deleteBackward()
        }
        textDocumentProxy.insertText(newText)
        lastCommittedText = newText
    }

    // MARK: - 按钮事件

    @objc private func handleHide() {
        dismissKeyboard()
    }

    @objc private func cycleEngine() {
        guard mode == .idle && !utteranceActive && !awaitingFinal else { return }
        let order: [EngineKind] = [.doubao, .whisper, .apple]
        let idx = order.firstIndex(of: engineKind) ?? 0
        let next = order[(idx + 1) % order.count]
        defaults.set(next.rawValue, forKey: "vk.engine")
        refreshModelButton()
        switch next {
        case .doubao:
            showStatus("识别引擎：豆包")
        case .whisper:
            showStatus("识别引擎：本地 Whisper（保持「声写」App 在后台）", hold: 2.6)
        case .apple:
            showStatus("识别引擎：苹果系统")
        }
    }

    @objc private func toggleLive() {
        guard mode == .idle && !utteranceActive && !awaitingFinal else { return }
        liveInsert.toggle()
        refreshLiveButton()
        showStatus(liveInsert ? "实时上屏：开" : "实时上屏：关", hold: 1.2)
    }

    @objc private func toggleLanguage() {
        guard mode == .idle && !utteranceActive && !awaitingFinal else { return }
        englishMode.toggle()
        langButton.setTitle(englishMode ? "EN" : "中", for: .normal)
        showStatus(englishMode ? "识别语言：English" : "识别语言：中文", hold: 1.4)
    }

    @objc private func punctTapped(_ sender: UIButton) {
        guard mode == .idle && !utteranceActive && !awaitingFinal else { return }
        guard sender.tag < puncts.count else { return }
        textDocumentProxy.insertText(puncts[sender.tag])
    }

    @objc private func spaceTapped() {
        guard mode == .idle && !utteranceActive && !awaitingFinal else { return }
        textDocumentProxy.insertText(" ")
    }

    @objc private func returnTapped() {
        guard mode == .idle && !utteranceActive && !awaitingFinal else { return }
        textDocumentProxy.insertText("\n")
    }

    @objc private func deleteDown() {
        guard mode == .idle && !utteranceActive && !awaitingFinal else { return }
        textDocumentProxy.deleteBackward()
        deleteTimer?.invalidate()
        let timer = Timer(timeInterval: 0.09, repeats: true) { [weak self] _ in
            self?.textDocumentProxy.deleteBackward()
        }
        RunLoop.main.add(timer, forMode: .common)
        deleteTimer = timer
    }

    @objc private func deleteUp() {
        deleteTimer?.invalidate()
        deleteTimer = nil
    }

    // MARK: - 顶栏左右滑动：移动输入框光标

    @objc private func handleCursorPan(_ gesture: UIPanGestureRecognizer) {
        guard mode == .idle && !utteranceActive && !awaitingFinal else { return }
        switch gesture.state {
        case .began:
            cursorPanPoints = 0
            cursorPanApplied = 0
        case .changed:
            let dx = gesture.translation(in: view).x
            gesture.setTranslation(.zero, in: view)
            cursorPanPoints += dx
            // 约 6pt 移动一个字符，手指一动光标立刻跟
            let desired = Int((cursorPanPoints / 6.0).rounded(.towardZero))
            applyCursorDelta(desired - cursorPanApplied)
            cursorPanApplied = desired
        case .ended, .cancelled:
            // 快速滑一下：按速度再补几个字符
            if gesture.state == .ended {
                let v = gesture.velocity(in: view).x
                if abs(v) > 450 {
                    let extra = max(-8, min(8, Int(v / 450)))
                    applyCursorDelta(extra)
                }
            }
            cursorPanPoints = 0
            cursorPanApplied = 0
        default:
            break
        }
    }

    private func applyCursorDelta(_ delta: Int) {
        guard delta != 0 else { return }
        let proxy = textDocumentProxy
        let step = delta > 0 ? 1 : -1
        var remaining = abs(delta)
        while remaining > 0 {
            proxy.adjustTextPosition(byCharacterOffset: step)
            remaining -= 1
        }
    }

    // MARK: - 说话横条

    @objc private func talkDown() {
        switch mode {
        case .idle:
            if awaitingFinal { return }
            mode = .held
            downTime = ProcessInfo.processInfo.systemUptime
            beginUtterance()
        case .latched:
            stopAndCommit()
        case .held:
            break
        }
    }

    @objc private func talkUpInside() {
        guard mode == .held else { return }
        if ProcessInfo.processInfo.systemUptime - downTime < 0.35 {
            // 轻点一下：锁定连续识别，再点一下结束
            if utteranceActive {
                mode = .latched
                setActiveStatus("正在聆听… 再点一下结束")
            }
        } else {
            stopAndCommit()
        }
    }

    @objc private func talkUpOutside() {
        guard mode == .held else { return }
        cancelListening()
    }

    @objc private func talkCancelled() {
        guard mode == .held else { return }
        cancelListening()
    }

    /// 手指进入/离开「上滑取消」区域
    private func cancelZoneChanged(_ cancelling: Bool) {
        guard mode == .held, utteranceActive else { return }
        talkButton.apply(cancelling ? .cancelling : .listening)
        setActiveStatus(cancelling ? "松开 取消" : "松开 发送 · 上滑 取消")
    }

    private func cancelListening() {
        guard utteranceActive || awaitingFinal || capture.isCapturing else {
            mode = .idle
            return
        }
        abortUtterance(message: "已取消")
    }
}

extension KeyboardViewController: UIGestureRecognizerDelegate {
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        // 点在按钮上的话交给按钮处理，其余区域才滑动移光标
        var v = touch.view
        while let cur = v {
            if cur is UIControl { return false }
            v = cur.superview
        }
        return true
    }
}
