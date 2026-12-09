import SwiftUI

/** "1:02.3": minutes, seconds and tenths, for the editor's times. */
func editClock(_ ms: Int64) -> String {
    let tenths = max(0, ms) / 100
    return String(format: "%d:%02d.%d", tenths / 600, (tenths / 10) % 60, tenths % 10)
}

/**
 * The song's waveform with what stays in orange: drag the start and end
 * handles to trim, drag a cut's edges to change it, tap to move the
 * playhead. Zoomed in, it scrolls sideways.
 */
struct WaveformEditor: View {
    @Environment(\.kultr) private var theme
    let model: SongEditorModel
    var height: CGFloat = 156

    var body: some View {
        GeometryReader { outer in
            let width = max(1, outer.size.width * model.zoom)
            ScrollView(.horizontal, showsIndicators: model.zoom > 1) {
                canvas(width: width)
                    .frame(width: width, height: height)
                    .coordinateSpace(name: "wave")
            }
            .scrollDisabled(model.zoom <= 1)
        }
        .frame(height: height)
    }

    private func x(_ ms: Int64, _ width: CGFloat) -> CGFloat {
        guard model.plan.durationMs > 0 else { return 0 }
        return CGFloat(Double(ms) / Double(model.plan.durationMs)) * width
    }

    private func ms(_ x: CGFloat, _ width: CGFloat) -> Int64 {
        guard width > 0 else { return 0 }
        return Int64((Double(min(max(0, x), width)) / Double(width) * Double(model.plan.durationMs)).rounded())
    }

    private func canvas(width: CGFloat) -> some View {
        let c = theme.colors
        let plan = model.plan
        return ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: theme.radii.md, style: .continuous)
                .fill(c.sand)
            bars(width: width)
            // What is trimmed away at either end.
            Rectangle().fill(c.ink.opacity(0.10))
                .frame(width: x(plan.start, width), height: height)
            Rectangle().fill(c.ink.opacity(0.10))
                .frame(width: max(0, width - x(plan.end, width)), height: height)
                .offset(x: x(plan.end, width))
            // Tap anywhere to move the playhead.
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture(coordinateSpace: .named("wave")) { location in
                    model.seek(ms(location.x, width))
                }
            ForEach(plan.cuts) { cut in
                let selected = model.selectedCutId == cut.id
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(c.danger.opacity(selected ? 0.24 : 0.14))
                    .overlay(
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .strokeBorder(c.danger.opacity(0.7), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                    )
                    .overlay(Image(systemName: "scissors").font(.system(size: 12, weight: .bold)).foregroundStyle(c.danger).padding(6), alignment: .top)
                    .frame(width: max(2, x(cut.to, width) - x(cut.from, width)), height: height)
                    .offset(x: x(cut.from, width))
                    .onTapGesture { model.selected = .cutFrom(cut.id) }
            }
            Rectangle()
                .fill(c.ink)
                .frame(width: 2, height: height)
                .offset(x: x(model.playhead, width) - 1)
                .allowsHitTesting(false)
            handle(.start, at: plan.start, width: width, color: c.accent)
            handle(.end, at: plan.end, width: width, color: c.accent)
            ForEach(plan.cuts) { cut in
                handle(.cutFrom(cut.id), at: cut.from, width: width, color: c.danger)
                handle(.cutTo(cut.id), at: cut.to, width: width, color: c.danger)
            }
        }
    }

    private func bars(width: CGFloat) -> some View {
        let c = theme.colors
        let peaks = model.peaks
        let kept = model.plan.kept
        let duration = Double(max(1, model.plan.durationMs))
        return Canvas { context, size in
            guard !peaks.isEmpty else { return }
            let step = size.width / CGFloat(peaks.count)
            let barWidth = max(1, step * 0.62)
            let middle = size.height / 2
            var keptPath = Path()
            var cutPath = Path()
            for (index, peak) in peaks.enumerated() {
                let ms = Int64((Double(index) + 0.5) / Double(peaks.count) * duration)
                let barHeight = max(2, CGFloat(peak) * (size.height - 16))
                let rect = CGRect(x: CGFloat(index) * step, y: middle - barHeight / 2, width: barWidth, height: barHeight)
                if kept.contains(where: { $0.contains(ms) }) {
                    keptPath.addRoundedRect(in: rect, cornerSize: CGSize(width: barWidth / 2, height: barWidth / 2))
                } else {
                    cutPath.addRoundedRect(in: rect, cornerSize: CGSize(width: barWidth / 2, height: barWidth / 2))
                }
            }
            context.fill(cutPath, with: .color(c.ink3.opacity(0.45)))
            context.fill(keptPath, with: .color(c.accent))
        }
        .frame(width: width, height: height)
        .allowsHitTesting(false)
    }

    private func handle(_ kind: SongEditorModel.Handle, at position: Int64, width: CGFloat, color: Color) -> some View {
        let selected = model.selected == kind
        return ZStack {
            Rectangle().fill(color).frame(width: selected ? 3 : 2, height: height)
            Capsule()
                .fill(color)
                .frame(width: selected ? 16 : 12, height: 38)
                .overlay(Capsule().fill(.white.opacity(0.85)).frame(width: 2, height: 16))
                .shadow(color: .black.opacity(0.25), radius: selected ? 4 : 2, y: 1)
        }
        .frame(width: 44, height: height)
        .contentShape(Rectangle())
        .offset(x: x(position, width) - 22)
        .highPriorityGesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .named("wave"))
                .onChanged { value in
                    if model.selected != kind {
                        model.selected = kind
                        Haptics.select()
                    }
                    model.move(kind, to: ms(value.location.x, width))
                }
                .onEnded { _ in Haptics.tap() }
        )
        .accessibilityLabel(label(kind))
        .accessibilityValue(editClock(position))
        .accessibilityAdjustableAction { direction in
            model.nudge(kind, by: direction == .increment ? 100 : -100)
        }
    }

    private func label(_ kind: SongEditorModel.Handle) -> String {
        switch kind {
        case .start: return "Start"
        case .end: return "End"
        case .cutFrom: return "Start of cut"
        case .cutTo: return "End of cut"
        }
    }
}
