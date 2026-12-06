import SwiftUI

struct WaveformView: View {
    let editor: AudioEditor
    let clip: AudioClip
    @State private var dragTarget: TimeField?
    @State private var isScrubbing = false
    @State private var grabOffset: CGFloat = 0

    var body: some View {
        VStack(spacing: 10) {
            GeometryReader { geometry in
                let inset: CGFloat = 10
                let width = max(1, geometry.size.width - inset * 2)
                let startX = inset + width * editor.start / clip.duration
                let endX = inset + width * editor.end / clip.duration
                let playX = inset + width * editor.playhead / clip.duration
                Canvas { context, size in
                    let selection = CGRect(x: startX, y: 0, width: endX - startX, height: size.height)
                    context.fill(Path(selection), with: .color(CutterStyle.blue.opacity(0.17)))
                    drawLevels(context, height: size.height, inset: inset, width: width,
                               selection: startX...endX)
                    for x in [startX, endX] {
                        let edge = CGRect(x: x - 1.5, y: 0, width: 3, height: size.height)
                        let grip = CGRect(x: x - 7, y: size.height / 2 - 24, width: 14, height: 48)
                        context.fill(Path(edge), with: .color(CutterStyle.blue))
                        context.fill(RoundedRectangle(cornerRadius: 5).path(in: grip), with: .color(CutterStyle.blue))
                        for offset in [-2.0, 2.0] {
                            let line = CGRect(x: x + offset - 0.5, y: size.height / 2 - 6, width: 1, height: 12)
                            context.fill(Path(line), with: .color(.white.opacity(0.8)))
                        }
                    }
                    let cursor = CGRect(x: playX - 1, y: 0, width: 2, height: size.height)
                    context.fill(Path(cursor), with: .color(.primary))
                }
                .background(CutterStyle.surface)
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            if !isScrubbing {
                                isScrubbing = true
                                let distanceToStart = abs(value.startLocation.x - startX)
                                let distanceToEnd = abs(value.startLocation.x - endX)
                                if min(distanceToStart, distanceToEnd) <= 19 {
                                    let targetsStart = distanceToStart <= distanceToEnd
                                    dragTarget = targetsStart ? .start : .end
                                    grabOffset = value.startLocation.x - (targetsStart ? startX : endX)
                                }
                                editor.pause()
                            }
                            let time = ((value.location.x - grabOffset - inset) / width) * clip.duration
                            if let dragTarget {
                                editor.setBoundary(dragTarget, time: time)
                            } else {
                                editor.seek(time)
                            }
                        }
                        .onEnded { _ in
                            dragTarget = nil
                            isScrubbing = false
                            grabOffset = 0
                        }
                )
                .accessibilityLabel("Audio waveform")
                .accessibilityValue(Timecode.editable(editor.playhead))
                .accessibilityAdjustableAction { direction in
                    let step = min(5, clip.duration / 10)
                    switch direction {
                    case .increment: editor.seek(editor.playhead + step)
                    case .decrement: editor.seek(editor.playhead - step)
                    @unknown default: break
                    }
                }
            }
            .frame(height: 235)

            GeometryReader { geometry in
                let intervals = geometry.size.width >= 590 ? 6 : 4
                let ticks = (0...intervals).map { clip.duration * Double($0) / Double(intervals) }
                HStack(spacing: 0) {
                    ForEach(ticks.indices, id: \.self) { index in
                        if index > 0 { Spacer(minLength: 0) }
                        Text(Timecode.ruler(ticks[index], showingFractions: clip.duration < Double(intervals)))
                            .font(.system(size: geometry.size.width >= 590 ? 16 : 12, weight: .medium).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 4)
            }
            .frame(height: 18)
            .accessibilityHidden(true)
        }
        .disabled(editor.isBusy)
    }

    private func drawLevels(
        _ context: GraphicsContext, height: CGFloat, inset: CGFloat, width: CGFloat,
        selection: ClosedRange<CGFloat>
    ) {
        let barCount = min(clip.levels.count, max(1, Int(width / 6)))
        let spacing = width / Double(barCount)
        var selectedBars = Path()
        var unselectedBars = Path()

        for index in 0..<barCount {
            let lower = index * clip.levels.count / barCount
            let upper = (index + 1) * clip.levels.count / barCount
            let level = clip.levels[lower..<upper].max() ?? 0
            let barHeight = max(3, CGFloat(level) * height * 0.88)
            let barWidth = min(4, spacing * 0.63)
            let x = inset + (Double(index) + 0.5) * spacing
            let rect = CGRect(x: x - barWidth / 2, y: (height - barHeight) / 2,
                              width: barWidth, height: barHeight)
            if selection.contains(x) {
                selectedBars.addRoundedRect(in: rect, cornerSize: CGSize(width: 2, height: 2))
            } else {
                unselectedBars.addRoundedRect(in: rect, cornerSize: CGSize(width: 2, height: 2))
            }
        }
        context.fill(unselectedBars, with: .color(Color.secondary.opacity(0.7)))
        context.fill(selectedBars, with: .color(CutterStyle.blue))
    }
}
