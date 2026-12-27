import QuartzCore
import SwiftUI
import UIKit

/** The K of the logo as one line, from its foot up and around, back to where it starts. */
struct KLine: Shape {
    /** How thick the line is, as a part of the whole. */
    static let weight: CGFloat = 49 / 596

    func path(in rect: CGRect) -> Path {
        // Drawn on the icon's own canvas, where it takes up 596 points around (512, 512).
        let scale = min(rect.width, rect.height) / 596
        func at(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.midX + (x - 512) * scale, y: rect.midY + (y - 512) * scale)
        }
        var path = Path()
        func arc(_ x: CGFloat, _ y: CGFloat, _ radius: CGFloat, _ from: Double, _ to: Double, back: Bool = false) {
            path.addArc(center: at(x, y), radius: radius * scale, startAngle: .degrees(from), endAngle: .degrees(to), clockwise: back)
        }
        path.move(to: at(257.8, 693.5))
        arc(339.7, 330.5, 81.9, 180, 360)
        arc(457.5, 397.1, 35.9, 180, 45, back: true)
        arc(690.8, 321.2, 75.4, 225, 405)
        arc(657.4, 512, 35.9, 225, 135, back: true)
        arc(690.8, 702.8, 75.4, -45, 135)
        arc(457.5, 626.9, 35.9, -45, -180, back: true)
        arc(339.7, 693.5, 81.9, 0, 180)
        path.closeSubpath()
        return path
    }

    static func stroke(_ size: CGFloat) -> StrokeStyle {
        StrokeStyle(lineWidth: size * weight, lineCap: .round, lineJoin: .round)
    }
}

/** The K in the accent, standing still. */
struct KMark: View {
    @Environment(\.kultr) private var theme
    let size: CGFloat

    var body: some View {
        KLine()
            .stroke(theme.colors.accent, style: KLine.stroke(size))
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

/**
 * What a fresh start of Kultr opens with: a line that draws the K, rests a
 * moment and makes way for the app, 1.5 seconds in all. A tap skips it. Not
 * shown when Kultr comes back from the background, nor with Reduce Motion.
 */
struct Opening: View {
    @Environment(\.kultr) private var theme
    @Environment(\.scenePhase) private var phase
    let onDone: () -> Void

    var body: some View {
        OpeningLayer(background: UIColor(theme.colors.background), runs: phase == .active, onDone: onDone)
            .ignoresSafeArea()
            .accessibilityHidden(true)
    }
}

/** Drawn by Core Animation, outside of the app: it stays smooth while Kultr is busy starting. */
private struct OpeningLayer: UIViewRepresentable {
    let background: UIColor
    let runs: Bool
    let onDone: () -> Void

    func makeUIView(context: Context) -> OpeningView { OpeningView(onDone: onDone) }

    func updateUIView(_ view: OpeningView, context: Context) {
        view.backgroundColor = background
        if runs { view.run() }
    }
}

private final class OpeningView: UIView {
    private static let draw = 0.95
    private static let rest = 0.35
    private static let leave = 0.2

    private let line = CAShapeLayer()
    private let onDone: () -> Void
    private var started = false
    private var leaving = false

    init(onDone: @escaping () -> Void) {
        self.onDone = onDone
        super.init(frame: .zero)
        line.fillColor = nil
        line.strokeColor = UIColor(red: 0xE8 / 255, green: 0x59 / 255, blue: 0x0C / 255, alpha: 1).cgColor
        line.lineCap = .round
        line.lineJoin = .round
        line.strokeEnd = 0
        line.opacity = 0
        layer.addSublayer(line)
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(skip)))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        let size = min(220, min(bounds.width, bounds.height) * 0.4)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        line.bounds = CGRect(x: 0, y: 0, width: size, height: size)
        line.position = CGPoint(x: bounds.midX, y: bounds.midY)
        line.path = KLine().path(in: line.bounds).cgPath
        line.lineWidth = size * KLine.weight
        CATransaction.commit()
    }

    func run() {
        guard !started else { return }
        started = true
        var end: CGFloat = 1
        #if DEBUG
        // For CI's picture: half drawn, and it stays like that.
        if let at = ScreenshotState.shared.openingAt { end = at }
        #endif
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        line.opacity = 1
        line.strokeEnd = end
        CATransaction.commit()
        if end < 1 { return }
        let drawing = CABasicAnimation(keyPath: "strokeEnd")
        drawing.fromValue = 0
        drawing.toValue = 1
        drawing.duration = Self.draw
        drawing.timingFunction = CAMediaTimingFunction(controlPoints: 0.45, 0, 0.55, 1)
        line.add(drawing, forKey: "drawing")
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64((Self.draw + Self.rest) * 1_000_000_000))
            self?.fade()
        }
    }

    @objc private func skip() { fade() }

    private func fade() {
        guard !leaving else { return }
        leaving = true
        isUserInteractionEnabled = false
        UIView.animate(withDuration: Self.leave, delay: 0, options: .curveEaseIn) {
            self.alpha = 0
            self.transform = CGAffineTransform(scaleX: 1.12, y: 1.12)
        } completion: { _ in
            self.onDone()
        }
    }
}

/** "Welcome, Mia", with covers from the library that was just opened. */
struct Greeting: View {
    @Environment(\.kultr) private var theme
    let name: String
    let onDone: () -> Void
    @State private var covers: [UIImage] = []
    @State private var shown = false
    @State private var named = false

    private static let row = 4
    /** Long enough to read and to see the covers arrive; a tap is faster. */
    private static let stay = 2.6
    private static let most = 4.5

    var body: some View {
        let gap: CGFloat = 10
        GeometryReader { proxy in
            let width = min(proxy.size.width - 48, 460)
            let side = (width - gap * CGFloat(Self.row - 1)) / CGFloat(Self.row)
            VStack(spacing: 28) {
                VStack(spacing: gap) {
                    ForEach(Array(stride(from: 0, to: covers.count, by: Self.row)), id: \.self) { start in
                        HStack(spacing: gap) {
                            ForEach(start..<min(start + Self.row, covers.count), id: \.self) { index in
                                Image(uiImage: covers[index])
                                    .resizable()
                                    .scaledToFill()
                                    .frame(width: side, height: side)
                                    .clipShape(RoundedRectangle(cornerRadius: theme.radii.xs, style: .continuous))
                                    .opacity(shown ? 1 : 0)
                                    .scaleEffect(shown || theme.reduceMotion ? 1 : 0.86)
                                    .animation(theme.reduceMotion ? nil : .easeOut(duration: 0.5).delay(Double(index) * 0.07), value: shown)
                            }
                        }
                    }
                }
                // Its room is there from the start, so the name doesn't jump. It
                // goes to the middle when there is nothing to show.
                .frame(width: width, height: shown && covers.isEmpty ? 0 : side * 2 + gap, alignment: .bottom)
                .accessibilityHidden(true)
                Text("Welcome, \(name)")
                    .font(KFont.headlineLarge)
                    .foregroundStyle(theme.colors.ink)
                    .multilineTextAlignment(.center)
                    .opacity(named ? 1 : 0)
                    .offset(y: named || theme.reduceMotion ? 0 : 10)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(.horizontal, 24)
        .background { PlainBackdrop() }
        .contentShape(Rectangle())
        .onTapGesture(perform: onDone)
        .accessibilityAddTraits(.isButton)
        .task {
            withAnimation(theme.reduceMotion ? nil : .easeOut(duration: 0.5)) { named = true }
            let began = Date()
            covers = await Self.load()
            // One frame without them, so they fade in rather than being there.
            try? await Task.sleep(nanoseconds: 50_000_000)
            withAnimation(theme.reduceMotion || !covers.isEmpty ? nil : .easeInOut(duration: 0.35)) { shown = true }
            #if DEBUG
            if ScreenshotState.shared.holds { return }
            #endif
            let left = Self.most - Date().timeIntervalSince(began)
            try? await Task.sleep(nanoseconds: UInt64(max(0, min(Self.stay, left)) * 1_000_000_000))
            if !Task.isCancelled { onDone() }
        }
    }

    /** Two full rows of covers or one, never a row with gaps. Fewer than a row stand in the middle. */
    private static func load() async -> [UIImage] {
        guard let client = AppGraph.shared.auth.client else { return [] }
        let found = Task { () -> [UIImage] in
            let albums = (try? await client.getAlbumList2(.random, size: row * 4)) ?? []
            let urls = albums.compactMap { client.coverArtUrl($0.coverArt, size: 400) }.prefix(row * 2)
            return await withTaskGroup(of: (Int, UIImage?).self) { group in
                for (index, url) in urls.enumerated() {
                    group.addTask { (index, await ImageLoader.shared.image(url, pixelSize: 400)) }
                }
                var images: [Int: UIImage] = [:]
                for await (index, image) in group { images[index] = image }
                return images.sorted { $0.key < $1.key }.map(\.value)
            }
        }
        // A slow server doesn't keep anybody waiting.
        let late = Task {
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            found.cancel()
        }
        let images = await found.value
        late.cancel()
        return images.count < row ? images : Array(images.prefix(images.count / row * row))
    }
}
