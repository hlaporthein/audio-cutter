import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif
    @State private var editor = AudioEditor()
    @State private var importing = false
    @State private var isDropTarget = false
    @FocusState private var focusedTime: TimeField?

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                sourceRow
                Divider()
                if let clip = editor.clip {
                    WaveformView(editor: editor, clip: clip)
                    transport
                    timecodeRow
                    Divider()
                    exportRow(for: clip)
                } else {
                    emptyState
                }
                if let notice = editor.notice {
                    Label(notice, systemImage: "checkmark.circle")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityAddTraits(.updatesFrequently)
                }
            }
            .padding(20)
            .frame(maxWidth: 920)
            .frame(maxWidth: .infinity)
        }
        .background(CutterStyle.background)
        .navigationTitle("Audio Cutter")
        .fileImporter(isPresented: $importing, allowedContentTypes: [.mp3, .wav]) { result in
            switch result {
            case .success(let url): editor.open(url)
            case .failure(let error): editor.errorMessage = error.localizedDescription
            }
        }
        .fileExporter(
            isPresented: $editor.isSaving,
            document: editor.exportDocument,
            contentTypes: [editor.exportFormat.contentType],
            defaultFilename: editor.exportName,
            onCompletion: { result in editor.finishSaving(result) },
            onCancellation: { editor.finishSaving(nil) }
        )
        .alert("Audio Cutter", isPresented: Binding(
            get: { editor.errorMessage != nil },
            set: { if !$0 { editor.errorMessage = nil } }
        )) {
            Button("OK") { editor.errorMessage = nil }
        } message: {
            Text(editor.errorMessage ?? "")
        }
        .onChange(of: focusedTime) { previous, _ in
            if let previous { editor.commit(previous) }
        }
        #if os(macOS)
        .dropDestination(for: URL.self) { urls, _ in
            guard !editor.isBusy, let url = urls.first, AudioFormat(url: url) != nil else { return false }
            editor.open(url)
            return true
        } isTargeted: {
            isDropTarget = $0
        }
        .overlay {
            if isDropTarget && !editor.isBusy {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(CutterStyle.blue, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                    .padding(8)
                    .allowsHitTesting(false)
            }
        }
        #endif
    }

    private var sourceRow: some View {
        HStack(spacing: 12) {
            Image(systemName: "waveform")
                .font(.system(size: 19, weight: .semibold))
                .foregroundStyle(editor.clip == nil ? CutterStyle.blue : Color.primary)
                .frame(width: 40, height: 40)
                .background(CutterStyle.surface, in: RoundedRectangle(cornerRadius: 10))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(editor.clip?.name ?? "No audio selected")
                    .font(.system(size: 16, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(editor.isLoading && editor.clip != nil ? "Reading audio…" : editor.clip?.details ?? "MP3 and WAV")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .layoutPriority(1)
            Spacer(minLength: 4)
            Button {
                focusedTime = nil
                importing = true
            } label: {
                Label("Open audio", systemImage: "folder")
                    .font(.system(size: 14, weight: .medium))
                    .fixedSize()
                    .padding(.horizontal, 11)
                    .frame(minHeight: 40)
                    .background {
                        RoundedRectangle(cornerRadius: 9).strokeBorder(CutterStyle.border)
                    }
            }
            .buttonStyle(.plain)
            .keyboardShortcut("o", modifiers: .command)
            .disabled(editor.isBusy)
            .help("Open an MP3 or WAV file")
        }
        .frame(minHeight: 46)
    }

    private var emptyState: some View {
        VStack(spacing: 13) {
            if editor.isLoading {
                ProgressView()
                Text("Reading audio…").font(.headline)
            } else {
                Image(systemName: "waveform")
                    .font(.system(size: 37, weight: .medium))
                    .foregroundStyle(CutterStyle.blue)
                    .frame(width: 76, height: 76)
                    .background(CutterStyle.blue.opacity(0.10), in: RoundedRectangle(cornerRadius: 20))
                    .accessibilityHidden(true)
                Text("Open an audio file")
                    .font(.title2.weight(.semibold))
                #if os(macOS)
                Text("Drop an MP3 or WAV here, or choose a file.")
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                #else
                Text("Choose an MP3 or WAV from Files.")
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                #endif
            }
        }
        .frame(maxWidth: .infinity)
        .frame(minHeight: 320)
        .padding(.horizontal, 12)
        .background(CutterStyle.surface, in: RoundedRectangle(cornerRadius: 14))
    }

    private var transport: some View {
        HStack(spacing: 14) {
            transportButton("Go to start", icon: "backward.end") { editor.jump(to: .start) }
            transportButton(editor.isPlaying ? "Pause" : "Play selection",
                            icon: editor.isPlaying ? "pause.fill" : "play.fill", prominent: true) {
                focusedTime = nil
                editor.togglePlayback()
            }
            .keyboardShortcut(.space, modifiers: [])
            transportButton("Go to end", icon: "forward.end") { editor.jump(to: .end) }
            transportButton(editor.loops ? "Turn looping off" : "Loop selection",
                            icon: "repeat", active: editor.loops) { editor.loops.toggle() }
            transportButton(editor.isMuted ? "Unmute" : "Mute",
                            icon: editor.isMuted ? "speaker.slash" : "speaker.wave.2",
                            active: editor.isMuted) { editor.isMuted.toggle() }
        }
        .frame(maxWidth: .infinity)
        .disabled(editor.isBusy)
    }

    private func transportButton(
        _ label: String, icon: String, active: Bool = false, prominent: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: prominent ? 17 : 15, weight: .semibold))
                .foregroundStyle(active ? CutterStyle.blue : Color.primary)
                .frame(width: 44, height: 44)
                .background {
                    if prominent || active {
                        Circle().fill(active ? CutterStyle.blue.opacity(0.12) : CutterStyle.surface)
                    }
                }
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .help(label)
    }

    private var timecodeRow: some View {
        HStack(alignment: .top, spacing: 12) {
            timeInput(.start)
            timeInput(.end)
            VStack(alignment: .leading, spacing: 8) {
                Text("Selected duration")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                Text(Timecode.editable(editor.selectionDuration))
                    .font(.system(size: 16).monospacedDigit())
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .padding(.horizontal, 9)
                    .background {
                        RoundedRectangle(cornerRadius: 9).strokeBorder(CutterStyle.border)
                    }
            }
            .frame(maxWidth: .infinity)
            .accessibilityElement(children: .combine)
        }
        .disabled(editor.isBusy)
    }

    private func timeInput(_ field: TimeField) -> some View {
        let caption = field == .start ? "Start time" : "End time"
        return VStack(alignment: .leading, spacing: 8) {
            Text(caption)
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
            TextField(caption, text: Binding(
                get: { editor.timeText(field) },
                set: { editor.setTimeText($0, for: field) }
            ))
            .textFieldStyle(.plain)
            .labelsHidden()
            .font(.system(size: 16).monospacedDigit())
            .focused($focusedTime, equals: field)
            .onSubmit {
                editor.commit(field)
                focusedTime = nil
            }
            #if os(iOS)
            .keyboardType(.numbersAndPunctuation)
            #endif
            .padding(.horizontal, 9)
            .frame(minHeight: 44)
            .background {
                RoundedRectangle(cornerRadius: 9)
                    .strokeBorder(focusedTime == field ? CutterStyle.blue : CutterStyle.border)
            }
            .accessibilityLabel(caption)
        }
        .frame(maxWidth: .infinity)
    }

    private var compactExport: Bool {
        #if os(iOS)
        horizontalSizeClass == .compact
        #else
        false
        #endif
    }

    private func exportRow(for clip: AudioClip) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            exportControls(for: clip)
            VStack(alignment: .leading, spacing: 4) {
                if let estimated = clip.estimatedSize(start: editor.start, end: editor.end,
                                                       format: editor.format, quality: editor.quality) {
                    let formatted = ByteCountFormatter.string(fromByteCount: estimated, countStyle: .file)
                    Text("Estimated size \(formatted)")
                        .font(.subheadline.weight(.semibold))
                }
                Text(editor.quality.detail(for: editor.format, source: clip))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
        }
    }

    private func exportControls(for clip: AudioClip) -> some View {
        let compact = compactExport
        let layout = compact
            ? AnyLayout(VStackLayout(spacing: 10))
            : AnyLayout(HStackLayout(spacing: 10))

        return layout {
            HStack(spacing: 10) {
                exportMenu("Export format", value: editor.format.rawValue) {
                    Picker("Export format", selection: $editor.format) {
                        ForEach(AudioFormat.allCases) { format in
                            Text(format.rawValue).tag(format)
                        }
                    }
                    .pickerStyle(.inline)
                }

                exportMenu("Quality", value: editor.quality.label) {
                    Picker("Quality", selection: $editor.quality) {
                        ForEach(ExportQuality.choices(for: editor.format, sampleRate: clip.sampleRate), id: \.self) { quality in
                            Text(quality.label).tag(quality)
                        }
                    }
                    .pickerStyle(.inline)
                }
            }

            Button {
                focusedTime = nil
                editor.prepareExport()
            } label: {
                HStack(spacing: 7) {
                    if editor.isEncoding {
                        ProgressView().controlSize(.small).tint(.white)
                        Text("Exporting…")
                    } else {
                        Image(systemName: "scissors")
                        Text("Cut & Export")
                    }
                }
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white)
                .fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, 14)
                .frame(maxWidth: compact ? .infinity : nil, minHeight: 60)
                .background(CutterStyle.action, in: RoundedRectangle(cornerRadius: 9))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .keyboardShortcut("e", modifiers: .command)
        }
        .disabled(editor.isBusy)
    }

    private func exportMenu<MenuContent: View>(
        _ title: LocalizedStringKey, value: String, @ViewBuilder choices: () -> MenuContent
    ) -> some View {
        Menu(content: choices) {
            HStack {
                VStack(alignment: .leading, spacing: 7) {
                    Text(title)
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                    Text(value)
                        .font(.system(size: 16, weight: .medium))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.down").font(.caption.weight(.semibold))
            }
            .padding(.horizontal, 12)
            .frame(minHeight: 60)
            .background {
                RoundedRectangle(cornerRadius: 9).strokeBorder(CutterStyle.border)
            }
            .contentShape(Rectangle())
        }
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityValue(value)
    }

}

enum CutterStyle {
    static let blue = Color(red: 0.23, green: 0.49, blue: 0.97)
    static let action = Color(red: 0.13, green: 0.35, blue: 0.88)
    static var surface: Color { .primary.opacity(0.042) }
    static var border: Color { .primary.opacity(0.14) }

    static var background: Color {
        #if os(macOS)
        Color(nsColor: .windowBackgroundColor)
        #else
        Color(uiColor: .systemBackground)
        #endif
    }
}

#Preview {
    ContentView()
}
