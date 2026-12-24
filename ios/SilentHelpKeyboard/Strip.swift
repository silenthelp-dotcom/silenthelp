// Compiled into the extension, and into the app only for the DEBUG
// -keyboardPreview screen.
#if SILENTHELP_KEYBOARD || DEBUG
import UIKit
import SilentHelpCore

/// The SilentHelp strip, shown in the suggestion bar's row when the policy
/// says so: message + "I'm joking" / "Talk to SilentHelp". Never takes focus
/// or blocks typing; a keyboard without Full Access cannot open URLs, so
/// "Talk to SilentHelp" expands help lines in place as plain text.
@MainActor
final class StripView: UIView {
    private let accent = UIView()
    private let message = UILabel()
    private let joking = PillButton(title: "I'm joking", accent: false)
    private let talk = PillButton(title: "Talk to SilentHelp", accent: true)
    var onJoking: (() -> Void)?
    var onTalk: (() -> Void)?

    var palette = KeyPalette(dark: true) { didSet { apply() } }

    override init(frame: CGRect) {
        super.init(frame: frame)
        accent.layer.cornerRadius = 1.5
        message.numberOfLines = 2
        message.adjustsFontSizeToFitWidth = true
        message.minimumScaleFactor = 0.75
        message.font = .systemFont(ofSize: 14, weight: .medium)
        joking.addAction(UIAction { [weak self] _ in self?.onJoking?() }, for: .touchUpInside)
        talk.addAction(UIAction { [weak self] _ in self?.onTalk?() }, for: .touchUpInside)
        [accent, message, joking, talk].forEach(addSubview)
        apply()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func set(_ text: String) {
        message.text = text
        accessibilityLabel = text
        setNeedsLayout()
    }

    private func apply() {
        accent.backgroundColor = palette.blue
        message.textColor = palette.text
        joking.palette = palette
        talk.palette = palette
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let h = bounds.height, pad: CGFloat = 10
        let bh = min(32, h - 8)
        let tw = talk.intrinsicContentSize.width, jw = joking.intrinsicContentSize.width
        talk.frame = CGRect(x: bounds.width - pad - tw, y: (h - bh) / 2, width: tw, height: bh)
        joking.frame = CGRect(x: talk.frame.minX - 6 - jw, y: (h - bh) / 2, width: jw, height: bh)
        accent.frame = CGRect(x: pad, y: 8, width: 3, height: h - 16)
        message.frame = CGRect(x: accent.frame.maxX + 8, y: 0, width: joking.frame.minX - 8 - accent.frame.maxX - 8, height: h)
    }
}

/// Capsule button like a keyboard key (or SilentHelp blue for the main action).
@MainActor
final class PillButton: UIButton {
    private let accent: Bool
    var palette = KeyPalette(dark: true) { didSet { apply() } }

    init(title: String, accent: Bool) {
        self.accent = accent
        super.init(frame: .zero)
        setTitle(title, for: .normal)
        titleLabel?.font = .systemFont(ofSize: 13, weight: .semibold)
        layer.cornerCurve = .continuous
        apply()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var isHighlighted: Bool { didSet { alpha = isHighlighted ? 0.6 : 1 } }

    override var intrinsicContentSize: CGSize {
        let w = titleLabel?.intrinsicContentSize.width ?? 0
        return CGSize(width: ceil(w) + 24, height: 32)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = bounds.height / 2
    }

    private func apply() {
        backgroundColor = accent ? palette.blue : palette.key
        setTitleColor(accent ? .white : palette.text, for: .normal)
    }
}

/// "Talk to SilentHelp": help lines in place of the bar until closed.
@MainActor
final class ExpandedHelpView: UIView {
    private let accent = UIView()
    private let title = UILabel()
    private let close = UIButton(type: .system)
    private var lines: [(UIImageView, UILabel)] = []
    var onClose: (() -> Void)?
    var palette = KeyPalette(dark: true) { didSet { apply() } }

    private static let help: [(String, String, String?)] = [
        ("phone.fill", "988", "call or text, any time"),
        ("message.fill", "Crisis Text Line", "text HOME to 741741"),
        ("app.fill", "Open the SilentHelp app", nil),
    ]

    override init(frame: CGRect) {
        super.init(frame: frame)
        accent.layer.cornerRadius = 1.5
        title.text = "You don't have to handle this alone."
        title.font = .systemFont(ofSize: 15, weight: .medium)
        close.setImage(UIImage(systemName: "xmark", withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold)), for: .normal)
        close.accessibilityLabel = "Close"
        close.addAction(UIAction { [weak self] _ in self?.onClose?() }, for: .touchUpInside)
        [accent, title, close].forEach(addSubview)
        for (symbol, _, _) in Self.help {
            let iv = UIImageView(image: UIImage(systemName: symbol, withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold)))
            iv.contentMode = .center
            let l = UILabel()
            addSubview(iv)
            addSubview(l)
            lines.append((iv, l))
        }
        apply()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    private func apply() {
        accent.backgroundColor = palette.blue
        title.textColor = palette.text
        close.tintColor = palette.secondaryText
        for (i, (iv, l)) in lines.enumerated() {
            iv.tintColor = palette.blueText
            let (_, head, detail) = Self.help[i]
            let s = NSMutableAttributedString(string: head, attributes: [
                .font: UIFont.systemFont(ofSize: 14, weight: .medium), .foregroundColor: palette.text])
            if let detail {
                s.append(NSAttributedString(string: "  " + detail, attributes: [
                    .font: UIFont.systemFont(ofSize: 13), .foregroundColor: palette.secondaryText]))
            }
            l.attributedText = s
            l.accessibilityLabel = detail.map { "\(head), \($0)" } ?? head
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let pad: CGFloat = 10, x = pad + 3 + 10
        accent.frame = CGRect(x: pad, y: 10, width: 3, height: bounds.height - 20)
        close.frame = CGRect(x: bounds.width - pad - 32, y: 6, width: 32, height: 32)
        title.frame = CGRect(x: x, y: 8, width: close.frame.minX - x, height: 28)
        var y: CGFloat = 42
        for (iv, l) in lines {
            iv.frame = CGRect(x: x, y: y, width: 18, height: 24)
            l.frame = CGRect(x: x + 26, y: y, width: bounds.width - x - 26 - pad, height: 24)
            y += 28
        }
    }
}
#endif
