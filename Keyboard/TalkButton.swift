import UIKit

/// 上下起伏的声波条（录音时显示在横条里）
final class WaveformView: UIView {

    /// 0...1，来自麦克风音量 rms
    var level: CGFloat = 0 {
        didSet {
            if level > 1 { level = 1 }
            if level < 0 { level = 0 }
        }
    }

    private let barCount = 29
    private var heights: [CGFloat] = []
    private var phases: [CGFloat] = []
    private var timer: Timer?
    private var time: CGFloat = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        contentMode = .redraw
        heights = [CGFloat](repeating: 0.15, count: barCount)
        phases = (0..<barCount).map { CGFloat($0) * 0.55 }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func startAnimating() {
        guard timer == nil else { return }
        time = 0
        let t = Timer(timeInterval: 1.0 / 24.0, repeats: true) { [weak self] _ in
            self?.step()
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func stopAnimating() {
        timer?.invalidate()
        timer = nil
    }

    private func step() {
        time += 0.16
        let amp = 0.18 + level * 0.82
        for i in 0..<barCount {
            let wave = 0.5 + 0.5 * sin(time * 1.7 + phases[i])
            let target = max(0.08, min(1.0, amp * (0.25 + 0.75 * wave)))
            heights[i] += (target - heights[i]) * 0.35
        }
        setNeedsDisplay()
    }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        let w = bounds.width
        let h = bounds.height
        let gap: CGFloat = 3
        let barW = max(1.5, (w - gap * CGFloat(barCount - 1)) / CGFloat(barCount))
        ctx.setFillColor(UIColor.white.cgColor)
        for i in 0..<barCount {
            let bh = max(3, heights[i] * h * 0.78)
            let x = CGFloat(i) * (barW + gap)
            let y = (h - bh) / 2
            let path = UIBezierPath(roundedRect: CGRect(x: x, y: y, width: barW, height: bh), cornerRadius: barW / 2)
            ctx.addPath(path.cgPath)
            ctx.fillPath()
        }
    }
}

/// 蓝色横条说话按钮：按住变声波横条，上滑取消，松手发送。
final class TalkButton: UIControl {

    enum State {
        case idle        // 蓝色横条 + 麦克风 + 按住说话
        case listening   // 蓝色横条 + 声波
        case cancelling  // 红色横条 + 松开 取消
        case finishing   // 蓝色横条 + 识别中…
    }

    private static let blueColors: [CGColor] = [
        UIColor(red: 0.26, green: 0.47, blue: 1.00, alpha: 1).cgColor,
        UIColor(red: 0.11, green: 0.35, blue: 0.95, alpha: 1).cgColor
    ]
    private static let redColors: [CGColor] = [
        UIColor(red: 1.00, green: 0.33, blue: 0.30, alpha: 1).cgColor,
        UIColor(red: 0.88, green: 0.15, blue: 0.15, alpha: 1).cgColor
    ]

    private let gradient = CAGradientLayer()
    private let contentStack = UIStackView()
    private let iconView = UIImageView()
    private let titleLabel = UILabel()
    private let waveform = WaveformView()
    private let cancelLabel = UILabel()

    private(set) var isCancelling = false
    var onCancelZoneChange: ((Bool) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        gradient.startPoint = CGPoint(x: 0, y: 0.5)
        gradient.endPoint = CGPoint(x: 1, y: 0.5)
        gradient.colors = Self.blueColors
        layer.insertSublayer(gradient, at: 0)
        layer.masksToBounds = true

        iconView.image = UIImage(systemName: "mic.fill", withConfiguration: UIImage.SymbolConfiguration(pointSize: 19, weight: .semibold))
        iconView.tintColor = .white
        titleLabel.text = "按住说话"
        titleLabel.font = .systemFont(ofSize: 19, weight: .semibold)
        titleLabel.textColor = .white

        contentStack.axis = .horizontal
        contentStack.alignment = .center
        contentStack.spacing = 6
        contentStack.isUserInteractionEnabled = false
        contentStack.addArrangedSubview(iconView)
        contentStack.addArrangedSubview(titleLabel)
        contentStack.translatesAutoresizingMaskIntoConstraints = false

        waveform.isHidden = true
        waveform.isUserInteractionEnabled = false
        waveform.translatesAutoresizingMaskIntoConstraints = false

        cancelLabel.text = "松开 取消"
        cancelLabel.font = .systemFont(ofSize: 17, weight: .semibold)
        cancelLabel.textColor = .white
        cancelLabel.textAlignment = .center
        cancelLabel.isHidden = true
        cancelLabel.isUserInteractionEnabled = false
        cancelLabel.translatesAutoresizingMaskIntoConstraints = false

        addSubview(waveform)
        addSubview(contentStack)
        addSubview(cancelLabel)

        NSLayoutConstraint.activate([
            contentStack.centerXAnchor.constraint(equalTo: centerXAnchor),
            contentStack.centerYAnchor.constraint(equalTo: centerYAnchor),

            waveform.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18),
            waveform.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -18),
            waveform.topAnchor.constraint(equalTo: topAnchor, constant: 10),
            waveform.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10),

            cancelLabel.centerXAnchor.constraint(equalTo: centerXAnchor),
            cancelLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        gradient.frame = bounds
        gradient.cornerRadius = bounds.height / 2
        CATransaction.commit()
    }

    func apply(_ state: State) {
        switch state {
        case .idle:
            setGradient(Self.blueColors)
            contentStack.isHidden = false
            iconView.isHidden = false
            titleLabel.text = "按住说话"
            waveform.isHidden = true
            waveform.stopAnimating()
            cancelLabel.isHidden = true
            isCancelling = false
        case .listening:
            setGradient(Self.blueColors)
            contentStack.isHidden = true
            waveform.level = 0
            waveform.isHidden = false
            waveform.startAnimating()
            cancelLabel.isHidden = true
            isCancelling = false
        case .cancelling:
            setGradient(Self.redColors)
            contentStack.isHidden = true
            waveform.isHidden = true
            waveform.stopAnimating()
            cancelLabel.isHidden = false
            isCancelling = true
        case .finishing:
            setGradient(Self.blueColors)
            contentStack.isHidden = false
            iconView.isHidden = true
            titleLabel.text = "识别中…"
            waveform.isHidden = true
            waveform.stopAnimating()
            cancelLabel.isHidden = true
            isCancelling = false
        }
    }

    func setLevel(_ rms: Float) {
        waveform.level = CGFloat(rms * 4.5)
    }

    private func setGradient(_ colors: [CGColor]) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        gradient.colors = colors
        CATransaction.commit()
    }

    // MARK: - 触摸跟踪（按住 / 上滑取消 / 松手发送）

    override func beginTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        isCancelling = false
        sendActions(for: .touchDown)
        return true
    }

    override func continueTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        let p = touch.location(in: self)
        let cancelling = p.y < -34   // 手指上移到横条上方 34pt 以上 → 进入取消区
        if cancelling != isCancelling {
            isCancelling = cancelling
            onCancelZoneChange?(cancelling)
        }
        return true
    }

    override func endTracking(_ touch: UITouch?, with event: UIEvent?) {
        var inside = false
        if let touch = touch {
            let p = touch.location(in: self)
            inside = bounds.contains(p) && !isCancelling
        }
        isCancelling = false
        if inside {
            sendActions(for: .touchUpInside)
        } else {
            sendActions(for: .touchUpOutside)
        }
    }

    override func cancelTracking(with event: UIEvent?) {
        isCancelling = false
        sendActions(for: .touchCancel)
    }
}
