import AVFoundation
import Foundation
import Observation

@MainActor
@Observable
final class AudioEditor {
    private(set) var clip: AudioClip?
    private(set) var start: TimeInterval = 0
    private(set) var end: TimeInterval = 0
    private(set) var playhead: TimeInterval = 0
    private(set) var isPlaying = false
    private(set) var isLoading = false
    private(set) var isEncoding = false
    private(set) var exportDocument: CutDocument?
    private(set) var exportFormat: AudioFormat = .mp3
    private(set) var exportName = "Audio Clip"
    private(set) var notice: String?
    var errorMessage: String?
    var isSaving = false
    var format: AudioFormat = .mp3
    private var qualityByFormat: [AudioFormat: ExportQuality] = [:]

    var quality: ExportQuality {
        get { qualityByFormat[format] ?? .matchSource }
        set { qualityByFormat[format] = newValue }
    }
    var loops = false
    var isMuted = false {
        didSet { player?.volume = isMuted ? 0 : 1 }
    }

    @ObservationIgnored private var player: AVAudioPlayer?
    @ObservationIgnored private var playbackTask: Task<Void, Never>?
    private var editedTimes: [TimeField: String] = [:]

    var selectionDuration: TimeInterval { end - start }
    var isBusy: Bool { isLoading || isEncoding || isSaving || exportDocument != nil }

    isolated deinit {
        playbackTask?.cancel()
        if let clip { AudioProcessing.removeWorkFile(clip.url) }
        if let exportDocument { AudioProcessing.removeWorkFile(exportDocument.url) }
    }

    func open(_ url: URL) {
        guard !isBusy else { return }
        pause()
        notice = nil
        isLoading = true
        Task {
            defer { isLoading = false }
            do {
                let newClip = try await Task.detached(priority: .userInitiated) {
                    try AudioProcessing.importClip(from: url)
                }.value
                let newPlayer: AVAudioPlayer
                do {
                    newPlayer = try AVAudioPlayer(contentsOf: newClip.url)
                    newPlayer.volume = isMuted ? 0 : 1
                } catch {
                    AudioProcessing.removeWorkFile(newClip.url)
                    throw error
                }
                let previousClip = clip
                clip = newClip
                player = newPlayer
                start = 0
                end = newClip.duration
                playhead = 0
                editedTimes.removeAll()
                format = AudioFormat(url: url) ?? .mp3
                qualityByFormat.removeAll()
                if let previousClip { AudioProcessing.removeWorkFile(previousClip.url) }
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    func timeText(_ field: TimeField) -> String {
        editedTimes[field] ?? Timecode.editable(field == .start ? start : end)
    }

    func setTimeText(_ text: String, for field: TimeField) {
        editedTimes[field] = text
    }

    func commit(_ field: TimeField) {
        guard let text = editedTimes.removeValue(forKey: field),
              text != Timecode.editable(field == .start ? start : end) else { return }
        guard let time = Timecode.parse(text) else {
            errorMessage = "Enter a time as seconds or minutes and seconds, such as 7.50 or 00:07.50."
            return
        }
        setBoundary(field, time: time)
    }

    func setBoundary(_ field: TimeField, time: TimeInterval) {
        guard let clip else { return }
        pause()
        notice = nil
        editedTimes.removeValue(forKey: field)
        let minimum = min(0.01, clip.duration)
        switch field {
        case .start:
            start = min(max(0, end - minimum), max(0, time))
        case .end:
            end = max(min(clip.duration, start + minimum), min(time, clip.duration))
        }
        if playhead < start || playhead > end { seek(field == .start ? start : end) }
    }

    func seek(_ time: TimeInterval) {
        guard let clip else { return }
        playhead = min(clip.duration, max(0, time))
        player?.currentTime = playhead
    }

    func jump(to field: TimeField) {
        pause()
        seek(field == .start ? start : end)
    }

    func togglePlayback() {
        if isPlaying {
            pause()
        } else {
            commitTimes()
            guard errorMessage == nil, let player else { return }
            if playhead < start || playhead >= end {
                seek(start)
            }
            do {
                #if os(iOS)
                try AVAudioSession.sharedInstance().setCategory(.playback)
                try AVAudioSession.sharedInstance().setActive(true)
                #endif
                guard player.play() else { throw ClipError.playback }
                isPlaying = true
                playbackTask = Task { [weak self] in
                    while !Task.isCancelled {
                        try? await Task.sleep(for: .milliseconds(15))
                        guard !Task.isCancelled, let self else { return }
                        self.updatePlayhead()
                    }
                }
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    func pause() {
        if let player, isPlaying {
            playhead = min(end, max(start, player.currentTime))
            player.pause()
        }
        playbackTask?.cancel()
        playbackTask = nil
        isPlaying = false
    }

    private func updatePlayhead() {
        guard let player else { return }
        let position = player.currentTime
        let reachedEnd = position >= end || (!player.isPlaying && playhead >= min(end, player.duration) - 0.08)
        if reachedEnd {
            if loops {
                seek(start)
                if !player.isPlaying && !player.play() { pause() }
            } else {
                pause()
                seek(end)
            }
        } else if player.isPlaying {
            playhead = position
        } else {
            playbackTask?.cancel()
            playbackTask = nil
            isPlaying = false
        }
    }

    func prepareExport() {
        guard !isBusy, let clip else { return }
        commitTimes()
        guard errorMessage == nil else { return }
        pause()
        notice = nil
        isEncoding = true
        let range = start...end
        let requestedFormat = format
        let requestedQuality = quality
        Task {
            defer { isEncoding = false }
            do {
                let file = try await Task.detached(priority: .userInitiated) {
                    try AudioProcessing.export(clip, start: range.lowerBound, end: range.upperBound,
                                               as: requestedFormat, quality: requestedQuality)
                }.value
                let name = (clip.name as NSString).deletingPathExtension
                exportFormat = requestedFormat
                exportName = "\(name)-trimmed"
                exportDocument = CutDocument(url: file)
                isSaving = true
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    func finishSaving(_ result: Result<URL, Error>?) {
        if let exportDocument {
            AudioProcessing.removeWorkFile(exportDocument.url)
        }
        exportDocument = nil

        switch result {
        case .success(let url): notice = "Saved \(url.lastPathComponent)"
        case .failure(let error): errorMessage = error.localizedDescription
        case nil: break
        }
    }

    private func commitTimes() {
        commit(.start)
        commit(.end)
    }
}
