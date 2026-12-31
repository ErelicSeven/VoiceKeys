import UIKit
import AVFoundation

@objc(KeyboardViewController)
final class KeyboardViewController: UIInputViewController {

    // MARK: - 状态

    private enum Mode {
        case idle, held, latched
    }

    private let engine = SpeechEngine()
    private var mode: Mode = .idle
    private var downTime: TimeInterval = 0
    private var liveInserted = ""
    private var deleteTimer: Timer?

    private let defaults = UserDefaults.standard

    /// 是否边识别边往输入框里上屏
    private var liveInsert: Bool {
        get {
            if defaults.object(forKey: "vk.liveInsert") == nil { return true }
            return defaults.bool(forKey: "vk.liveInsert")
        }
        set { defaults.set(newValue, forKey: "vk.liveInsert") }
    }

    /// 识别语言：false = 中文，true = 英文
    private var englishMode: Bool {
        get { defaults.bool(forKey: "vk.english") }
        set { defaults.set(newValue, forKey: "vk.english") }
    }

    private let placeholderText = "识别结果会显示在这里"
    private let puncts = ["，", "。", "？", "！"]

    // MARK: - 界面控件

    private let statusLabel = UILabel()
    private let previewLabel = UILabel()
    private let micButton = MicButton()
    private let captionLabel = UILabel()
    private let liveButton = UIButton(type: .system)
    private let langButton = UIButton(type: .system)
    private let deleteButton = UIButton(type: .system)

    // MARK: - 生命周期

    override func viewDidLoad() {
        super.viewDidLoad()
        buildUI()
        bindEngine()
        refreshUI()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        deleteTimer?.invalidate()
        deleteTimer = nil
        if mode != .idle {
            cancelListening()
        } else {
            engine.cancel()
        }
    }

    // MARK: - 界面

    private func buildUI() {
        let height = view.heightAnchor.constraint(equalToConstant: 306)
        height.priority = UILayoutPriority(999)
        height.isActive = true

        view.backgroundColor = .kbBackground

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
        statusLabel.minimumScaleFactor = 0.7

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
        previewBox.backgroundColor = .kbKey
        previewBox.layer.cornerRadius = 10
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
            previewBox.heightAnchor.constraint(greaterThanOrEqualToConstant: 40),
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
        deleteButton.backgroundColor = .kbKey
        deleteButton.layer.cornerRadius = 8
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

        // 根布局
        let root = UIStackView(arrangedSubviews: [topBar, previewBox, micRow, toolsRow, bottomRow])
        root.axis = .vertical
        root.spacing = 6
        root.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(root)
        NSLayoutConstraint.activate([
            root.topAnchor.constraint(equalTo: view.topAnchor, constant: 4),
            root.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 8),
            root.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -8),
            root.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -2),
        ])
    }

    private func makeKeyButton(_ title: String) -> UIButton {
        let button = UIButton(type: .system)
        button.setTitle(title, for: .normal)
        button.titleLabel?.font = .systemFont(ofSize: 18, weight: .regular)
        button.setTitleColor(.kbKeyText, for: .normal)
        button.backgroundColor = .kbKey
        button.layer.cornerRadius = 8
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
        langButton.backgroundColor = .kbKey
        langButton.layer.cornerRadius = 8
    }

    private func bindEngine() {
        engine.onPhase = { [weak self] phase in
            guard let self = self else { return }
            if phase == .listening {
                self.statusLabel.text = "正在聆听…"
            } else if phase == .finishing {
                self.statusLabel.text = "识别中…"
            }
        }
        engine.onPartial = { [weak self] text in
            guard let self = self else { return }
            self.previewLabel.text = text
            self.previewLabel.textColor = .label
            if self.liveInsert {
                self.replaceLive(with: text)
            }
        }
        engine.onFinal = { [weak self] text in
            self?.finishUtterance(text)
        }
        engine.onError = { [weak self] message in
            self?.failUtterance(message)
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
        liveInsert.toggle()
        liveButton.setTitle(liveInsert ? "实时上屏 开" : "实时上屏 关", for: .normal)
        liveButton.setTitleColor(liveInsert ? .systemBlue : .secondaryLabel, for: .normal)
    }

    @objc private func toggleLanguage() {
        guard mode == .idle else { return }
        englishMode.toggle()
        langButton.setTitle(englishMode ? "EN" : "中", for: .normal)
        statusLabel.text = englishMode ? "识别语言：English" : "识别语言：中文"
    }

    @objc private func punctTapped(_ sender: UIButton) {
        guard mode == .idle else { return }
        guard sender.tag < puncts.count else { return }
        textDocumentProxy.insertText(puncts[sender.tag])
    }

    @objc private func spaceTapped() {
        guard mode == .idle else { return }
        textDocumentProxy.insertText(" ")
    }

    @objc private func returnTapped() {
        guard mode == .idle else { return }
        textDocumentProxy.insertText("\n")
    }

    @objc private func deleteDown() {
        guard mode == .idle else { return }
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

    // MARK: - 语音

    @objc private func micDown() {
        switch mode {
        case .idle:
            mode = .held
            downTime = ProcessInfo.processInfo.systemUptime
            startListening()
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
            mode = .latched
            captionLabel.text = "再点一下结束"
            statusLabel.text = "正在聆听…（点按结束）"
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

    private func startListening() {
        removeLiveInserted()
        liveInserted = ""
        previewLabel.text = "…"
        previewLabel.textColor = .secondaryLabel
        let locale = Locale(identifier: englishMode ? "en-US" : "zh-CN")
        if engine.start(locale: locale) {
            micButton.setRecording(true)
            captionLabel.text = "松开上屏"
            statusLabel.text = "正在聆听…"
        } else {
            mode = .idle
            micButton.setRecording(false)
        }
    }

    private func stopAndCommit() {
        mode = .idle
        micButton.setRecording(false)
        captionLabel.text = "识别中…"
        statusLabel.text = "识别中…"
        engine.stop()
    }

    private func cancelListening() {
        mode = .idle
        micButton.setRecording(false)
        captionLabel.text = "按住说话"
        engine.cancel()
        removeLiveInserted()
        liveInserted = ""
        previewLabel.text = placeholderText
        previewLabel.textColor = .tertiaryLabel
        statusLabel.text = "已取消"
    }

    private func finishUtterance(_ text: String) {
        mode = .idle
        micButton.setRecording(false)
        captionLabel.text = "按住说话"
        if liveInsert {
            replaceLive(with: text)
        } else if !text.isEmpty {
            textDocumentProxy.insertText(text)
        }
        liveInserted = ""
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
        mode = .idle
        micButton.setRecording(false)
        captionLabel.text = "按住说话"
        removeLiveInserted()
        liveInserted = ""
        previewLabel.text = placeholderText
        previewLabel.textColor = .tertiaryLabel
        statusLabel.text = message
    }

    /// 把输入框里「上一次实时上屏的临时文字」替换成新的文字。
    private func replaceLive(with text: String) {
        let proxy = textDocumentProxy
        let oldCount = liveInserted.count
        if oldCount > 0 {
            for _ in 0..<oldCount {
                proxy.deleteBackward()
            }
        }
        if !text.isEmpty {
            proxy.insertText(text)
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
}
