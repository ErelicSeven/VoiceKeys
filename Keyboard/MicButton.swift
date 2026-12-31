import UIKit

/// 圆形麦克风按钮：自行处理触摸，支持「按住」与「滑出取消」。
final class MicButton: UIControl {

    private let iconView = UIImageView()
    private var lastInside = true

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = UIColor.systemBlue
        layer.cornerRadius = 29
        iconView.tintColor = UIColor.white
        iconView.contentMode = .center
        iconView.isUserInteractionEnabled = false
        iconView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(iconView)
        NSLayoutConstraint.activate([
            iconView.centerXAnchor.constraint(equalTo: centerXAnchor),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconView.widthAnchor.constraint(equalTo: widthAnchor),
            iconView.heightAnchor.constraint(equalTo: heightAnchor),
        ])
        setRecording(false)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func setRecording(_ on: Bool) {
        backgroundColor = on ? UIColor.systemRed : UIColor.systemBlue
        let config = UIImage.SymbolConfiguration(pointSize: 24, weight: .semibold)
        let name = on ? "waveform" : "mic.fill"
        iconView.image = UIImage(systemName: name, withConfiguration: config)
    }

    override func beginTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        lastInside = true
        sendActions(for: .touchDown)
        return true
    }

    override func continueTracking(_ touch: UITouch, with event: UIEvent?) -> Bool {
        let inside = bounds.contains(touch.location(in: self))
        if inside != lastInside {
            lastInside = inside
            alpha = inside ? 1.0 : 0.55
        }
        return true
    }

    override func endTracking(_ touch: UITouch?, with event: UIEvent?) {
        alpha = 1.0
        if let touch = touch, bounds.contains(touch.location(in: self)) {
            sendActions(for: .touchUpInside)
        } else {
            sendActions(for: .touchUpOutside)
        }
    }

    override func cancelTracking(with event: UIEvent?) {
        alpha = 1.0
        sendActions(for: .touchCancel)
    }
}
