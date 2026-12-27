import SwiftUI

/** The line drawings of the tour, in the look of the logo. The same as in Kultr on the web and for Android. */
struct TourDrawing: View {
    enum Name {
        case mix, konnekt, edit, offline, widget, yours
    }

    @Environment(\.kultr) private var theme
    let name: Name

    /** Drawn on a canvas of 216 by 140, moved in by 8 and 2. */
    private static let canvas = CGSize(width: 216, height: 140)
    private static let line = StrokeStyle(lineWidth: 6, lineCap: .round, lineJoin: .round)

    /** x, height and whether it stands back: like a waveform's, around the middle. */
    private typealias Bar = (x: CGFloat, height: CGFloat, quiet: Bool)
    private static let mix: [Bar] = [
        (4, 30, false), (24, 58, false), (44, 96, false), (64, 64, false), (84, 38, true),
        (104, 38, true), (124, 64, false), (144, 104, false), (164, 60, false), (184, 30, false),
    ]
    private static let cut: [Bar] = [
        (6, 40, false), (26, 74, false), (62, 50, true), (82, 84, true), (102, 42, true),
        (142, 88, false), (162, 52, false), (182, 30, false),
    ]

    var body: some View {
        let accent = theme.colors.accent
        let quiet = theme.colors.ink3.opacity(0.55)
        let ground = theme.colors.background
        Canvas { context, size in
            let scale = min(size.width / Self.canvas.width, size.height / Self.canvas.height)
            context.translateBy(x: (size.width - Self.canvas.width * scale) / 2, y: (size.height - Self.canvas.height * scale) / 2)
            context.scaleBy(x: scale, y: scale)
            context.translateBy(x: 8, y: 2)

            func stroke(_ path: Path, _ colour: Color = accent) {
                context.stroke(path, with: .color(colour), style: Self.line)
            }
            func box(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat, _ radius: CGFloat, _ colour: Color = accent) {
                stroke(Path(roundedRect: CGRect(x: x, y: y, width: width, height: height), cornerRadius: radius, style: .circular), colour)
            }
            func lines(_ all: [[CGPoint]], _ colour: Color = accent) {
                var path = Path()
                for points in all { path.addLines(points) }
                stroke(path, colour)
            }
            func bars(_ list: [Bar]) {
                for bar in list { box(bar.x, 70 - bar.height / 2, 13, bar.height, 6.5, bar.quiet ? quiet : accent) }
            }
            func play(_ corners: [CGPoint]) {
                var path = Path()
                path.addLines(corners)
                path.closeSubpath()
                context.fill(path, with: .color(accent))
                stroke(path)
            }
            func knob(_ x: CGFloat, _ y: CGFloat, _ radius: CGFloat, _ inside: Color) {
                let path = Path(ellipseIn: CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2))
                context.fill(path, with: .color(inside))
                stroke(path)
            }
            func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x, y: y) }

            switch name {
            case .mix:
                bars(Self.mix)
            case .konnekt:
                box(14, 30, 112, 72, 10)
                lines([[p(4, 118), p(136, 118)], [p(164, 58), p(178, 58)]])
                box(150, 46, 42, 76, 11)
                play([p(62, 54), p(62, 78), p(82, 66)])
                var waves = Path()
                waves.move(to: p(160, 24))
                waves.addQuadCurve(to: p(182, 24), control: p(171, 15))
                waves.move(to: p(152, 13))
                waves.addQuadCurve(to: p(190, 13), control: p(171, -2))
                stroke(waves)
            case .edit:
                bars(Self.cut)
                lines([[p(50, 14), p(50, 126)], [p(130, 14), p(130, 126)]])
                knob(50, 14, 6, accent)
                knob(130, 14, 6, accent)
            case .offline:
                box(46, 16, 108, 108, 22)
                lines([[p(100, 42), p(100, 90)], [p(80, 72), p(100, 92), p(120, 72)]])
            case .widget:
                box(62, 6, 76, 128, 18)
                box(76, 26, 48, 34, 9)
                play([p(94, 35), p(94, 51), p(108, 43)])
                lines([78, 96].flatMap { y in [80, 97, 114].map { x in [p(x, y), p(x + 6, y)] } }, quiet)
            case .yours:
                lines([34, 70, 106].map { y in [p(20, y), p(180, y)] })
                knob(66, 34, 13, ground)
                knob(138, 70, 13, ground)
                knob(92, 106, 13, ground)
            }
        }
        .accessibilityHidden(true)
    }
}
