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
        case doubao, apple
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
    private var capturedBytes = 0
    private var deleteTimer: Timer?
    private var appleFallback: DispatchWorkItem?

    private let defaults = UserDefaults.standard

    /// 是否边识别边往输入框里上屏
    private var liveInsert: Bool {
        get {
            if defaults.object(forKey: "vk.liveInsert") == nil { return true }
            return defaults.bool(forKey: "vk.liveInsert")
        }
        set { defaults.set(newValue, forKey: "vk.liveInsert") }
    }

    /// 苹果系统识别语言：false = 中文，true = 英文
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

    private let placeholderText = "识别结果会显示在这里"
    private let puncts = ["，", "。", "？", "！"]
    private let doubaoPacketBytes = 6400   // 200ms @ 16kHz/16bit 单声道
    private let maxUtteranceBytes = 16000 * 2 * 55

    // MARK: - 界面控件

    private let statusLabel = UILabel()
    private let previewLabel = UILabel()
    private let micButton = MicButton()
    private let captionLabel = UILabel()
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
            abortUtterance(message: "按住说话，松开上屏")
        }
    }

    private func updateHeightIfNeeded() {
        guard let hc = heightConstraint else { return }
        // 内容固定需要 262pt；底部安全区（Home 指示条/系统底栏）按实际加上
        let target = 262 + view.safeAreaInsets.bottom
        if abs(hc.constant - target) > 0.5 {
            hc.constant = target
        }
    }

    // MARK: - 界面

    private func buildUI() {
        let height = view.heightAnchor.constraint(equalToConstant: 262)
        height.priority = UILayoutPriority(999)
        height.isActive = true
        heightConstraint = height

        // 关键：透明背景，透出系统键盘容器自己的圆角材质（iOS 26 是圆角玻璃底板），
        // 顶部/底部和系统容器连成一体，不再出现“白边 + 灰块”的断层。
        view.backgroundColor = .clear
        view.isOpaque = false

        // 顶栏：地球键 + 状态 + 实时上屏开关 + 收起
        let globeButton = UIButton(type: .system)
        globeButton.setImage(UIImage(systemName: "globe"), for: .normal)
        globeButton.tintColor = .label
        globeButton.accessibilityLabel = "切换输入法"
        globeButton.addTarget(self, action: #selector(handleGlobe), for: .touchUpInside)

        statusLabel.font = .systemFont(ofSize: 13, weight: .medium)
        statusLabel.textColor = .secondaryLabel
        statusLabel.textAlignment = .center
        statusLabel.adjustsFontSizeToFitWidth = true
        statusLabel.minimumScaleFactor = 0.65

        liveButton.titleLabel?.font = .systemFont(ofSize: 12, weight: .medium)
        liveButton.addTarget(self, action: #selector(toggleLive), for: .touchUpInside)

        let hideButton = UIButton(type: .system)
        hideButton.setImage(UIImage(systemName: "chevron.down"), for: .normal)
        hideButton.tintColor = .label
        hideButton.accessibilityLabel = "收起键盘"
        hideButton.addTarget(self, action: #selector(handleHide), for: .touchUpInside)

        let topBar = UIStackView(arrangedSubviews: [globeButton, statusLabel, liveButton, hideButton])
        topBar.axis = .horizontal
        topBar.alignment = .center
        topBar.spacing = 6
        topBar.heightAnchor.constraint(equalToConstant: 28).isActive = true
        globeButton.widthAnchor.constraint(equalToConstant: 32).isActive = true
        hideButton.widthAnchor.constraint(equalToConstant: 32).isActive = true

        // 识别预览框
        let previewBox = UIView()
        applyCardStyle(previewBox, radius: 10)
        previewLabel.font = .systemFont(ofSize: 15)
        previewLabel.numberOfLines = 2
        previewLabel.translatesAutoresizingMaskIntoConstraints = false
        previewBox.addSubview(previewLabel)
        NSLayoutConstraint.activate([
            previewLabel.leadingAnchor.constraint(equalTo: previewBox.leadingAnchor, constant: 10),
            previewLabel.trailingAnchor.constraint(equalTo: previewBox.trailingAnchor, constant: -10),
            previewLabel.centerYAnchor.constraint(equalTo: previewBox.centerYAnchor),
            previewLabel.topAnchor.constraint(greaterThanOrEqualTo: previewBox.topAnchor, constant: 4),
            previewLabel.bottomAnchor.constraint(lessThanOrEqualTo: previewBox.bottomAnchor, constant: -4),
            previewBox.heightAnchor.constraint(equalToConstant: 44),
        ])

        // 麦克风
        micButton.widthAnchor.constraint(equalToConstant: 58).isActive = true
        micButton.heightAnchor.constraint(equalToConstant: 58).isActive = true
        micButton.addTarget(self, action: #selector(micDown), for: .touchDown)
        micButton.addTarget(self, action: #selector(micUpInside), for: .touchUpInside)
        micButton.addTarget(self, action: #selector(micUpOutside), for: .touchUpOutside)
        micButton.addTarget(self, action: #selector(micCancelled), for: .touchCancel)

        captionLabel.font = .systemFont(ofSize: 12, weight: .medium)
        captionLabel.textColor = .secondaryLabel
        captionLabel.textAlignment = .center

        let micColumn = UIStackView(arrangedSubviews: [micButton, captionLabel])
        micColumn.axis = .vertical
        micColumn.alignment = .center
        micColumn.spacing = 2

        let micRow = UIStackView(arrangedSubviews: [micColumn])
        micRow.axis = .horizontal
        micRow.alignment = .center
        micRow.distribution = .equalCentering
        micRow.heightAnchor.constraint(equalToConstant: 78).isActive = true

        // 标点 + 中英切换
        var toolViews: [UIView] = []
        for (index, punct) in puncts.enumerated() {
            let button = makeKeyButton(punct)
            button.tag = index
            button.addTarget(self, action: #selector(punctTapped(_:)), for: .touchUpInside)
            toolViews.append(button)
        }
        langButton.addTarget(self, action: #selector(toggleLanguage), for: .touchUpInside)
        toolViews.append(langButton)

        let toolsRow = UIStackView(arrangedSubviews: toolViews)
        toolsRow.axis = .horizontal
        toolsRow.spacing = 5
        toolsRow.distribution = .fillEqually
        toolsRow.heightAnchor.constraint(equalToConstant: 36).isActive = true

        // 底栏：退格 / 空格 / 换行
        deleteButton.setImage(UIImage(systemName: "delete.left"), for: .normal)
        deleteButton.tintColor = .kbKeyText
        applyCardStyle(deleteButton, radius: 8)
        deleteButton.addTarget(self, action: #selector(deleteDown), for: .touchDown)
        deleteButton.addTarget(self, action: #selector(deleteUp), for: [.touchUpInside, .touchUpOutside, .touchCancel])

        let spaceButton = makeKeyButton("空格")
        spaceButton.addTarget(self, action: #selector(spaceTapped), for: .touchUpInside)

        let returnButton = makeKeyButton("换行")
        returnButton.addTarget(self, action: #selector(returnTapped), for: .touchUpInside)

        let bottomRow = UIStackView(arrangedSubviews: [deleteButton, spaceButton, returnButton])
        bottomRow.axis = .horizontal
        bottomRow.spacing = 5
        bottomRow.distribution = .fill
        bottomRow.heightAnchor.constraint(equalToConstant: 44).isActive = true
        spaceButton.widthAnchor.constraint(equalTo: deleteButton.widthAnchor, multiplier: 2.4).isActive = true
        returnButton.widthAnchor.constraint(equalTo: deleteButton.widthAnchor, multiplier: 1.4).isActive = true

        // 根布局（顶部对齐，底部留白由透明背景透出系统材质）
        let root = UIStackView(arrangedSubviews: [topBar, previewBox, micRow, toolsRow, bottomRow])
        root.axis = .vertical
        root.spacing = 6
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

    private func refreshUI() {
        previewLabel.text = placeholderText
        previewLabel.textColor = .tertiaryLabel
        statusLabel.text = "按住说话，松开上屏"
        captionLabel.text = "按住说话"
        liveButton.setTitle(liveInsert ? "实时上屏 开" : "实时上屏 关", for: .normal)
        liveButton.setTitleColor(liveInsert ? .systemBlue : .secondaryLabel, for: .normal)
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
        defaults.set(raw, forKey: "vk.lastImport")
        statusLabel.text = "已导入语音配置"
    }

    // MARK: - 录音回调

    private func bindCapture() {
        capture.onReady = { [weak self] in
            guard let self = self else { return }
            if self.mode == .idle && !self.utteranceActive && self.statusLabel.text == "语音引擎准备中…" {
                self.statusLabel.text = "按住说话，松开上屏"
            }
        }
        capture.onStarted = { [weak self] in
            guard let self = self else { return }
            if self.utteranceActive {
                self.statusLabel.text = self.engineKind == .doubao ? "正在聆听（豆包）…" : "正在聆听…"
            }
        }
        capture.onAudio = { [weak self] data, rms in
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
        if engineKind == .doubao {
            doubaoBuffer.append(data)
            while doubaoBuffer.count >= doubaoPacketBytes {
                let chunk = Data(doubaoBuffer.prefix(doubaoPacketBytes))
                doubaoBuffer.removeFirst(doubaoPacketBytes)
                asrClient?.sendAudio(chunk)
            }
        } else {
            appendAppleAudio(data)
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
        // 按下麦克风时再试一次导入，确保刚在 App 里发送的配置立刻生效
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

        // 清理上一轮残留
        asrClient?.cancel()
        asrClient = nil
        speechTask?.cancel()
        speechTask = nil
        speechRequest = nil
        doubaoBuffer.removeAll()
        capturedBytes = 0
        lastPartialText = ""
        liveInserted = ""
        appleFallback?.cancel()
        appleFallback = nil

        if kind == .doubao {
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
        } else {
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
        }

        utteranceActive = true
        previewLabel.text = "…"
        previewLabel.textColor = .secondaryLabel

        let started = capture.start()
        if kind == .doubao {
            asrClient?.start()
        }
        if started {
            micButton.setRecording(true)
            captionLabel.text = "松开上屏"
            statusLabel.text = kind == .doubao ? "正在聆听（豆包）…" : "正在聆听…"
        } else {
            abortUtterance(message: "语音引擎还没准备好，请稍后再按")
        }
    }

    private func stopAndCommit() {
        guard utteranceActive else { return }
        mode = .idle
        awaitingFinal = true
        micButton.setRecording(false)
        captionLabel.text = "识别中…"
        statusLabel.text = "识别中…"
        if capture.isCapturing {
            capture.stop()   // 同步触发 captureEnded("stopped")
        } else {
            captureEnded("stopped")
        }
    }

    private func captureEnded(_ reason: String) {
        guard utteranceActive else { return }
        if reason == "stopped" {
            if engineKind == .doubao {
                let rest = doubaoBuffer
                doubaoBuffer.removeAll()
                asrClient?.finish(lastPcm: rest)
            } else {
                speechRequest?.endAudio()
                let work = DispatchWorkItem { [weak self] in
                    guard let self = self, self.utteranceActive else { return }
                    self.finishWithText(self.lastPartialText)
                }
                appleFallback?.cancel()
                appleFallback = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 3.0, execute: work)
            }
        } else if !lastPartialText.isEmpty {
            finishWithText(lastPartialText)
            statusLabel.text = "采集中断，已上屏已识别部分"
        } else {
            failUtterance("麦克风采集失败：\(reason)")
        }
    }

    private func handlePartial(_ text: String) {
        guard utteranceActive else { return }
        lastPartialText = text
        previewLabel.text = text.isEmpty ? "…" : text
        previewLabel.textColor = .label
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
        if liveInsert {
            replaceLive(with: text)
        } else if !text.isEmpty {
            textDocumentProxy.insertText(text)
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
        liveInserted = ""
        micButton.setRecording(false)
        captionLabel.text = "按住说话"
        if text.isEmpty {
            previewLabel.text = placeholderText
            previewLabel.textColor = .tertiaryLabel
            statusLabel.text = "没听清，再说一次"
        } else {
            previewLabel.text = text
            previewLabel.textColor = .label
            statusLabel.text = "已上屏"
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
        micButton.setRecording(false)
        captionLabel.text = "按住说话"
        previewLabel.text = placeholderText
        previewLabel.textColor = .tertiaryLabel
        statusLabel.text = message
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

    // MARK: - 按钮事件

    @objc private func handleGlobe() {
        advanceToNextInputMode()
    }

    @objc private func handleHide() {
        dismissKeyboard()
    }

    @objc private func toggleLive() {
        guard mode == .idle && !utteranceActive && !awaitingFinal else { return }
        liveInsert.toggle()
        liveButton.setTitle(liveInsert ? "实时上屏 开" : "实时上屏 关", for: .normal)
        liveButton.setTitleColor(liveInsert ? .systemBlue : .secondaryLabel, for: .normal)
    }

    @objc private func toggleLanguage() {
        guard mode == .idle && !utteranceActive && !awaitingFinal else { return }
        englishMode.toggle()
        langButton.setTitle(englishMode ? "EN" : "中", for: .normal)
        statusLabel.text = englishMode ? "苹果识别语言：English" : "苹果识别语言：中文"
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

    // MARK: - 麦克风按钮

    @objc private func micDown() {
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

    @objc private func micUpInside() {
        guard mode == .held else { return }
        if ProcessInfo.processInfo.systemUptime - downTime < 0.35 {
            // 轻点一下：锁定连续识别，再点一次结束
            if utteranceActive {
                mode = .latched
                captionLabel.text = "再点一下结束"
                statusLabel.text = "正在聆听…（点按结束）"
            }
        } else {
            stopAndCommit()
        }
    }

    @objc private func micUpOutside() {
        guard mode == .held else { return }
        cancelListening()
    }

    @objc private func micCancelled() {
        guard mode == .held else { return }
        cancelListening()
    }

    private func cancelListening() {
        guard utteranceActive || awaitingFinal || capture.isCapturing else {
            mode = .idle
            return
        }
        abortUtterance(message: "已取消")
    }
}
