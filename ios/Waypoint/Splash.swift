import SwiftUI
import UIKit

extension Notification.Name {
    /// Home has its first trips on screen (or couldn't get them): the splash can lift.
    static let wpHomeReady = Notification.Name("wpHomeReady")
}

/// The splash while the app opens (Dec 2026, the user asked for one): the chart star on the board black, like the app
/// icon and the website's splash (public/index.html).
///
/// iPhone's own launch screen comes first (project.yml UILaunchScreen: the SplashBackground colour and the LaunchMark
/// picture, the same star at the same 84 points in the middle of the screen), and this picks up from it without a jump.
/// The star gives a quarter turn (it looks the same every 90°, so each turn ends where it began) while WAYPOINT rises in
/// under it. It lifts away once the app knows who is signed in and Home has its trips (2 s more at most), and not
/// before 0.8 s, so a quick start doesn't flash it. Drawn with UIKit, so its motion runs on iPhone's render server and
/// stays smooth while the first screen is being built behind it.
struct SplashCurtain: UIViewRepresentable {
    enum Stage {
        /// Still asking the server who is signed in.
        case checking
        /// Signed in: waiting for Home's trips, 2 seconds at most.
        case signedIn
        /// Time to go (the sign-in screen, or Home with its trips).
        case ready
    }
    let stage: Stage
    let done: () -> Void

    func makeUIView(context: Context) -> SplashView { SplashView() }

    func updateUIView(_ v: SplashView, context: Context) {
        v.onDone = done
        switch stage {
        case .checking: break
        case .signedIn: v.leave(within: 2)
        case .ready: v.leave(within: 0)
        }
    }
}

final class SplashView: UIView {
    /// Called once the splash has faded out (RootView then removes it).
    var onDone: () -> Void = {}

    /// The star's size: the same as the launch screen's LaunchMark picture.
    static let markSize: CGFloat = 84
    /// The shortest time on screen, so a quick start doesn't flash it.
    private static let shortest: CFTimeInterval = 0.8

    private static let boardColor = UIColor(red: 0.067, green: 0.075, blue: 0.094, alpha: 1)
    private static let starColor = UIColor(red: 0.949, green: 0.953, blue: 0.961, alpha: 1)
    private static let wordColor = UIColor(red: 0.953, green: 0.965, blue: 0.984, alpha: 1)
    private static let noteColor = UIColor(red: 0.557, green: 0.573, blue: 0.604, alpha: 1)

    /// The black and everything on it: this fades, not the view SwiftUI places.
    private let content = UIView()
    /// Grows as the splash leaves.
    private let lift = UIView()
    /// Turns.
    private let mark = UIView()
    private let star = CAShapeLayer()
    private let word = UILabel()
    private let slow = UILabel()
    private var shownAt: CFTimeInterval?
    /// The latest moment to go, once the app has said when.
    private var deadline: CFTimeInterval?
    /// Which scheduled departure is the current one (a later, earlier deadline replaces it).
    private var generation = 0
    private var leaving = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        content.backgroundColor = Self.boardColor
        addSubview(content)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        star.path = Self.starPath(size: Self.markSize)
        star.fillColor = Self.starColor.cgColor
        star.fillRule = .evenOdd
        star.frame = CGRect(x: 0, y: 0, width: Self.markSize, height: Self.markSize)
        CATransaction.commit()
        mark.layer.addSublayer(star)
        lift.addSubview(mark)
        content.addSubview(lift)

        // The website's splash word: bold, widely spaced capitals. No spacing after the last letter, so the word sits
        // in the middle under the star.
        let text = NSMutableAttributedString(string: "WAYPOINT", attributes: [
            .font: UIFont.systemFont(ofSize: 30, weight: .bold),
            .foregroundColor: Self.wordColor,
            .kern: 30 * 0.22,
        ])
        text.addAttribute(.kern, value: 0, range: NSRange(location: text.length - 1, length: 1))
        word.attributedText = text
        word.alpha = 0
        content.addSubview(word)

        slow.text = "Taking longer than usual…"
        slow.font = .systemFont(ofSize: 14)
        slow.textColor = Self.noteColor
        slow.textAlignment = .center
        slow.alpha = 0
        content.addSubview(slow)

        isAccessibilityElement = true
        accessibilityLabel = "Loading Waypoint"
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// The app icon's star (public/icon.svg's 68…444 window), the same shape as WaypointMark: four points with curved
    /// sides and a round cut-out in the middle.
    static func starPath(size: CGFloat) -> CGPath {
        let k = size / 376
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: (x - 68) * k, y: (y - 68) * k) }
        let path = CGMutablePath()
        path.move(to: p(256, 92))
        path.addQuadCurve(to: p(420, 256), control: p(272, 240))
        path.addQuadCurve(to: p(256, 420), control: p(272, 272))
        path.addQuadCurve(to: p(92, 256), control: p(240, 272))
        path.addQuadCurve(to: p(256, 92), control: p(240, 240))
        path.closeSubpath()
        path.addEllipse(in: CGRect(x: (236 - 68) * k, y: (236 - 68) * k, width: 40 * k, height: 40 * k))
        return path
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // bounds and center (not frame), so the leaving scale can't upset the layout.
        content.bounds = CGRect(origin: .zero, size: bounds.size)
        content.center = CGPoint(x: bounds.midX, y: bounds.midY)
        // The star in the very middle of the screen, where the launch screen put it.
        let mid = CGPoint(x: bounds.width / 2, y: bounds.height / 2)
        let s = Self.markSize
        lift.bounds = CGRect(x: 0, y: 0, width: s, height: s)
        lift.center = mid
        mark.bounds = lift.bounds
        mark.center = CGPoint(x: s / 2, y: s / 2)
        let w = word.intrinsicContentSize
        word.bounds = CGRect(origin: .zero, size: w)
        word.center = CGPoint(x: mid.x, y: mid.y + s / 2 + 18 + w.height / 2)
        let n = slow.intrinsicContentSize
        slow.bounds = CGRect(origin: .zero, size: n)
        slow.center = CGPoint(x: mid.x, y: bounds.height - safeAreaInsets.bottom - 40 - n.height / 2)
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil, shownAt == nil else { return }
        shownAt = CACurrentMediaTime()
        if UIAccessibility.isReduceMotionEnabled {
            word.alpha = 1
        } else {
            word.transform = CGAffineTransform(translationX: 0, y: 8)
            UIView.animate(withDuration: 0.45, delay: 0.12, options: [.curveEaseOut], animations: {
                self.word.alpha = 1
                self.word.transform = .identity
            }, completion: nil)
            turn()
        }
        // A slow start (a weak signal, or the server taking its time): say so after 6 s, like the website.
        UIView.animate(withDuration: 0.3, delay: 6, options: [], animations: { self.slow.alpha = 1 }, completion: nil)
        if deadline != nil { schedule() }
    }

    /// A quarter turn every 1.4 s while the app gets ready, settling with a small overshoot; for 6 s at most, so no
    /// motion runs on and on.
    private func turn() {
        let a = CAKeyframeAnimation(keyPath: "transform.rotation.z")
        let q = Double.pi / 2
        a.values = [0.0, q + 0.06, q - 0.012, q, q]
        a.keyTimes = [0, 0.36, 0.48, 0.56, 1]
        let ease = CAMediaTimingFunction(name: .easeInEaseOut)
        a.timingFunctions = [ease, ease, ease, CAMediaTimingFunction(name: .linear)]
        a.duration = 1.4
        a.repeatDuration = 6
        a.beginTime = CACurrentMediaTime() + 0.05
        a.fillMode = .backwards
        mark.layer.add(a, forKey: "turn")
    }

    /// Go within `seconds` (0: as soon as it may), but never before it has been up for `shortest`.
    func leave(within seconds: CFTimeInterval) {
        guard !leaving else { return }
        let at = CACurrentMediaTime() + seconds
        if let d = deadline, d <= at { return }
        deadline = at
        if shownAt != nil { schedule() }
    }

    private func schedule() {
        guard let d = deadline, let start = shownAt else { return }
        generation += 1
        let g = generation
        let wait = max(0, max(d, start + Self.shortest) - CACurrentMediaTime())
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
            guard let self, self.generation == g else { return }
            self.go()
        }
    }

    /// Fades out while the star grows a little, as if flying on into the app; taps reach the app at once.
    private func go() {
        guard !leaving else { return }
        leaving = true
        isUserInteractionEnabled = false
        let still = UIAccessibility.isReduceMotionEnabled
        UIView.animate(withDuration: still ? 0.2 : 0.32, delay: 0, options: [.curveEaseIn, .beginFromCurrentState], animations: {
            self.content.alpha = 0
            if !still {
                self.content.transform = CGAffineTransform(scaleX: 1.03, y: 1.03)
                self.lift.transform = CGAffineTransform(scaleX: 1.3, y: 1.3)
            }
        }, completion: { _ in self.onDone() })
    }
}
