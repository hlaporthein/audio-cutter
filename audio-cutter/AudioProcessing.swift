import AudioToolbox
import AVFoundation
import Foundation
import SwiftUI
import UniformTypeIdentifiers

enum AudioFormat: String, CaseIterable, Identifiable, Sendable {
    case mp3 = "MP3"
    case wav = "WAV"

    var id: Self { self }
    var fileExtension: String { rawValue.lowercased() }
    var contentType: UTType { self == .mp3 ? .mp3 : .wav }

    init?(url: URL) {
        self.init(rawValue: url.pathExtension.uppercased())
    }
}

enum ExportQuality: Hashable, Sendable {
    case matchSource
    case mp3Bitrate(Int32)
    case wavPCM(bits: Int, floatingPoint: Bool)

    var label: String {
        switch self {
        case .matchSource: return "Match source"
        case .mp3Bitrate(let bitrate):
            return switch bitrate {
            case 320: "Maximum quality"
            case 256: "Very high quality"
            case 192: "High quality"
            case 160: "Good quality"
            case 128: "Balanced"
            case 96: "Small file"
            case 64: "Smaller file"
            default: "Smallest file"
            }
        case .wavPCM(let bits, let floatingPoint):
            if floatingPoint { return "For editing" }
            switch bits {
            case 24: return "High quality"
            case 16: return "Standard quality"
            default: return "Smallest file"
            }
        }
    }

    func detail(for format: AudioFormat, source: AudioClip) -> String {
        switch self {
        case .matchSource:
            if format == .wav {
                return source.sourcePCM == nil
                    ? "Saves the selected audio as uncompressed WAV."
                    : "Keeps the source WAV quality."
            }
            return source.isMP3
                ? "Keeps the original MP3 audio without re-encoding."
                : "Creates a high-quality MP3. Size depends on the audio."
        case .mp3Bitrate(let bitrate):
            switch bitrate {
            case 192...: return "More detail, larger file."
            case 128...: return "A balance between sound quality and file size."
            case 64...: return "Uses less space with some loss of detail."
            default: return "Uses the least space. Best for speech."
            }
        case .wavPCM(let bits, let floatingPoint):
            if floatingPoint { return "A larger WAV for further audio editing." }
            switch bits {
            case 24: return "Keeps more detail when the source has it."
            case 16: return "A standard WAV for everyday listening."
            default: return "Uses the least WAV space, with a more noticeable drop in quality."
            }
        }
    }

    func wavEncoding(matching source: WAVEncoding?) -> WAVEncoding {
        if case .wavPCM(let bits, let floatingPoint) = self {
            return WAVEncoding(bits: bits, floatingPoint: floatingPoint)
        }
        return source ?? WAVEncoding(bits: 24, floatingPoint: false)
    }

    static func choices(for format: AudioFormat, sampleRate: Double) -> [Self] {
        switch format {
        case .mp3:
            let outputRate = MP3Writer.outputSampleRate(for: sampleRate)
            let supported = MP3Writer.bitrates(for: outputRate)
            let presets: [Int32] = [32, 64, 96, 128, 160, 192, 256, 320]
            return [.matchSource] + presets.reversed().filter { supported.contains($0) }.map(Self.mp3Bitrate)
        case .wav:
            return [.matchSource, .wavPCM(bits: 32, floatingPoint: true),
                    .wavPCM(bits: 24, floatingPoint: false), .wavPCM(bits: 16, floatingPoint: false),
                    .wavPCM(bits: 8, floatingPoint: false)]
        }
    }
}

struct WAVEncoding: Sendable {
    let bits: Int
    let floatingPoint: Bool

    init(bits: Int, floatingPoint: Bool) {
        self.bits = bits
        self.floatingPoint = floatingPoint
    }

    init?(_ format: AVAudioFormat) {
        let description = format.streamDescription.pointee
        guard description.mFormatID == kAudioFormatLinearPCM else { return nil }
        let bits = Int(description.mBitsPerChannel)
        let floatingPoint = description.mFormatFlags & kAudioFormatFlagIsFloat != 0
        guard (floatingPoint ? [32, 64] : [8, 16, 24, 32]).contains(bits) else { return nil }
        self.init(bits: bits, floatingPoint: floatingPoint)
    }
}

struct AudioClip: Sendable {
    let url: URL
    let name: String
    let frames: AVAudioFramePosition
    let sampleRate: Double
    let channels: Int
    let levels: [Float]
    let sourcePCM: WAVEncoding?
    let fileSize: Int64?
    let audioDataSize: Double?

    var isMP3: Bool { AudioFormat(url: url) == .mp3 }
    var duration: TimeInterval { Double(frames) / sampleRate }

    func estimatedSize(start: TimeInterval, end: TimeInterval, format: AudioFormat, quality: ExportQuality) -> Int64? {
        let bounds = sampleRange(start: start, end: end)
        let frameCount = bounds.count
        let seconds = Double(frameCount) / sampleRate
        let bytes: Double

        switch (format, quality) {
        case (.wav, _):
            let encoding = quality.wavEncoding(matching: sourcePCM)
            // Core Audio reserves space for the WAV header and metadata.
            bytes = Double(frameCount) * Double(channels) * Double(encoding.bits / 8) + 4096
        case (.mp3, .mp3Bitrate(let bitrate)):
            guard channels <= 2 else { return nil }
            bytes = seconds * Double(bitrate) * 125 + 500
        case (.mp3, .matchSource) where isMP3:
            if bounds.lowerBound == 0 && bounds.upperBound == frames { return fileSize }
            guard let audioDataSize = audioDataSize ?? fileSize.map(Double.init) else { return nil }
            bytes = audioDataSize * Double(frameCount) / Double(frames) + 2000
        default:
            return nil
        }

        return Int64(exactly: bytes.rounded(.up))
    }

    func sampleRange(start: TimeInterval, end: TimeInterval) -> Range<AVAudioFramePosition> {
        let first = min(frames - 1, max(0, AVAudioFramePosition((start * sampleRate).rounded())))
        let last = min(frames, max(first + 1, AVAudioFramePosition((end * sampleRate).rounded())))
        return first..<last
    }

    var details: String {
        let channelLabel = switch channels {
        case 1: "Mono"
        case 2: "Stereo"
        default: "\(channels) channels"
        }
        let rate = (sampleRate / 1000).formatted(.number.precision(.fractionLength(0...3)))
        return "\(Timecode.editable(duration)) · \(channelLabel) · \(rate) kHz"
    }
}

enum ClipError: LocalizedError {
    case unsupportedFormat
    case emptyAudio
    case bufferUnavailable
    case unreadableAudio
    case mp3ChannelCount
    case mp3Encoding
    case mp3FrameCopy
    case playback

    var errorDescription: String? {
        switch self {
        case .unsupportedFormat: "Choose an MP3 or WAV file."
        case .emptyAudio: "This file contains no playable audio."
        case .bufferUnavailable: "The audio buffer could not be created."
        case .unreadableAudio: "The file ended before the selected audio could be read."
        case .mp3ChannelCount: "MP3 supports mono and stereo. Choose WAV to export this multichannel selection."
        case .mp3Encoding: "The selection could not be encoded as MP3."
        case .mp3FrameCopy: "The original MP3 frames could not be copied for this selection."
        case .playback: "The audio could not be played."
        }
    }
}

enum AudioProcessing {
    private static let chunkSize: AVAudioFrameCount = 16_384

    static func importClip(from source: URL) throws -> AudioClip {
        guard let format = AudioFormat(url: source) else { throw ClipError.unsupportedFormat }
        let directory = try makeWorkDirectory()
        let localFile = directory.appendingPathComponent("source.\(format.fileExtension)")
        let hasAccess = source.startAccessingSecurityScopedResource()
        defer { if hasAccess { source.stopAccessingSecurityScopedResource() } }

        do {
            var coordinationError: NSError?
            var copyResult: Result<Void, Error>?
            NSFileCoordinator().coordinate(readingItemAt: source, options: [], error: &coordinationError) { url in
                copyResult = Result { try FileManager.default.copyItem(at: url, to: localFile) }
            }
            if let coordinationError { throw coordinationError }
            guard let copyResult else { throw ClipError.unreadableAudio }
            try copyResult.get()
            return try analyze(localFile, name: source.lastPathComponent)
        } catch {
            removeWorkFile(localFile)
            throw error
        }
    }

    static func analyze(_ url: URL, name: String) throws -> AudioClip {
        let file = try AVAudioFile(forReading: url)
        let format = file.processingFormat
        let frameCount = file.length
        guard frameCount > 0, format.sampleRate > 0, format.channelCount > 0 else { throw ClipError.emptyAudio }
        let binCount = Int(min(frameCount, 750))
        var levels = [Float](repeating: 0, count: binCount)
        let framesPerBin = Double(frameCount) / Double(binCount)
        let buffer = try makeBuffer(for: file)
        guard let samples = buffer.floatChannelData else { throw ClipError.bufferUnavailable }

        var cursor: AVAudioFramePosition = 0
        while cursor < frameCount {
            try file.read(into: buffer, frameCount: AVAudioFrameCount(min(Int64(chunkSize), frameCount - cursor)))
            guard buffer.frameLength > 0 else { break }
            for frame in 0..<Int(buffer.frameLength) {
                let bin = min(binCount - 1, Int(Double(cursor + Int64(frame)) / framesPerBin))
                for channel in 0..<Int(format.channelCount) {
                    let sample = abs(samples[channel][frame])
                    if sample.isFinite { levels[bin] = max(levels[bin], sample) }
                }
            }
            cursor += AVAudioFramePosition(buffer.frameLength)
        }

        guard cursor > 0 else { throw ClipError.emptyAudio }
        if let peak = levels.max(), peak > 0 {
            levels = levels.map { sqrt($0 / peak) }
        }
        let fileSize = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init)
        let audioDataSize = AudioFormat(url: url) == .mp3 ? mp3AudioDataSize(at: url) : nil
        return AudioClip(url: url, name: name, frames: cursor, sampleRate: format.sampleRate,
                         channels: Int(format.channelCount), levels: levels, sourcePCM: WAVEncoding(file.fileFormat),
                         fileSize: fileSize, audioDataSize: audioDataSize)
    }

    private static func mp3AudioDataSize(at url: URL) -> Double? {
        var file: AudioFileID?
        guard AudioFileOpenURL(url as CFURL, .readPermission, kAudioFileMP3Type, &file) == noErr, let file else { return nil }
        defer { AudioFileClose(file) }

        var bytes: UInt64 = 0
        var size = UInt32(MemoryLayout.size(ofValue: bytes))
        guard AudioFileGetProperty(file, kAudioFilePropertyAudioDataByteCount, &size, &bytes) == noErr,
              bytes > 0 else { return nil }
        return Double(bytes)
    }

    static func export(
        _ clip: AudioClip, start: TimeInterval, end: TimeInterval,
        as format: AudioFormat, quality: ExportQuality = .matchSource
    ) throws -> URL {
        let bounds = clip.sampleRange(start: start, end: end)
        let firstFrame = bounds.lowerBound
        let lastFrame = bounds.upperBound
        let directory = try makeWorkDirectory()
        let url = directory.appendingPathComponent("clip.\(format.fileExtension)")

        do {
            if format == .mp3, quality == .matchSource, clip.isMP3 {
                try MP3FrameCopy.write(clip, from: firstFrame, to: lastFrame, at: url)
                return url
            }
            let file = try AVAudioFile(forReading: clip.url)
            file.framePosition = firstFrame
            let frameCount = lastFrame - firstFrame
            switch format {
            case .wav:
                try writeWAV(from: file, frameCount: frameCount, quality: quality, to: url)
            case .mp3:
                guard clip.channels <= 2 else { throw ClipError.mp3ChannelCount }
                let bitrate: Int32?
                if case .mp3Bitrate(let selectedBitrate) = quality {
                    bitrate = selectedBitrate
                } else {
                    bitrate = nil
                }
                try MP3Writer.write(from: file, frameCount: frameCount, bitrate: bitrate, to: url)
            }
            return url
        } catch {
            removeWorkFile(url)
            throw error
        }
    }

    static func stream(
        from file: AVAudioFile, frameCount: AVAudioFramePosition, use: (AVAudioPCMBuffer) throws -> Void
    ) throws {
        let buffer = try makeBuffer(for: file)
        var remaining = frameCount
        while remaining > 0 {
            let requested = AVAudioFrameCount(min(remaining, Int64(chunkSize)))
            try file.read(into: buffer, frameCount: requested)
            guard buffer.frameLength > 0 else { throw ClipError.unreadableAudio }
            try use(buffer)
            remaining -= AVAudioFramePosition(buffer.frameLength)
        }
    }

    private static func writeWAV(
        from file: AVAudioFile, frameCount: AVAudioFramePosition, quality: ExportQuality, to url: URL
    ) throws {
        let source = file.fileFormat
        let sourceEncoding = WAVEncoding(source)
        let encoding = quality.wavEncoding(matching: sourceEncoding)
        var settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: source.sampleRate,
            AVNumberOfChannelsKey: source.channelCount,
            AVLinearPCMBitDepthKey: encoding.bits,
            AVLinearPCMIsFloatKey: encoding.floatingPoint,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ]
        if let layout = source.settings[AVChannelLayoutKey] {
            settings[AVChannelLayoutKey] = layout
        }

        // Keep the original sample precision for 32-bit integer and 64-bit float PCM.
        if let sourceEncoding, !sourceEncoding.floatingPoint && sourceEncoding.bits == 32 {
            let integerFile = try AVAudioFile(forReading: file.url, commonFormat: .pcmFormatInt32, interleaved: false)
            integerFile.framePosition = file.framePosition
            try writePCM(from: integerFile, frameCount: frameCount, settings: settings, to: url)
        } else if sourceEncoding?.bits == 64 {
            let floatFile = try AVAudioFile(forReading: file.url, commonFormat: .pcmFormatFloat64, interleaved: true)
            floatFile.framePosition = file.framePosition
            if encoding.floatingPoint && encoding.bits == 64 {
                try writeFloat64WAV(from: floatFile, frameCount: frameCount, to: url)
            } else {
                try writePCM(from: floatFile, frameCount: frameCount, settings: settings, to: url)
            }
        } else {
            try writePCM(from: file, frameCount: frameCount, settings: settings, to: url)
        }
    }

    private static func writePCM(
        from file: AVAudioFile, frameCount: AVAudioFramePosition, settings: [String: Any], to url: URL
    ) throws {
        let output = try AVAudioFile(forWriting: url, settings: settings,
                                     commonFormat: file.processingFormat.commonFormat,
                                     interleaved: file.processingFormat.isInterleaved)
        try stream(from: file, frameCount: frameCount) { try output.write(from: $0) }
    }

    private static func writeFloat64WAV(from file: AVAudioFile, frameCount: AVAudioFramePosition, to url: URL) throws {
        // AVAudioFile's WAV writer selects Float32 even when given Float64 settings.
        var description = file.processingFormat.streamDescription.pointee
        var output: ExtAudioFileRef?
        try checkAudioStatus(ExtAudioFileCreateWithURL(
            url as CFURL, kAudioFileWAVEType, &description, file.fileFormat.channelLayout?.layout, 0, &output
        ))
        guard let output else { throw ClipError.bufferUnavailable }

        do {
            try checkAudioStatus(ExtAudioFileSetProperty(
                output, kExtAudioFileProperty_ClientDataFormat,
                UInt32(MemoryLayout.size(ofValue: description)), &description
            ))
            try stream(from: file, frameCount: frameCount) { buffer in
                try checkAudioStatus(ExtAudioFileWrite(output, buffer.frameLength, buffer.audioBufferList))
            }
        } catch {
            ExtAudioFileDispose(output)
            throw error
        }
        try checkAudioStatus(ExtAudioFileDispose(output))
    }

    private static func checkAudioStatus(_ status: OSStatus) throws {
        guard status == noErr else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
    }

    private static func makeBuffer(for file: AVAudioFile) throws -> AVAudioPCMBuffer {
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: chunkSize) else {
            throw ClipError.bufferUnavailable
        }
        return buffer
    }

    private static func makeWorkDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("AudioCutter", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    static func removeWorkFile(_ url: URL) {
        try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
    }
}

struct CutDocument: FileDocument {
    static let readableContentTypes: [UTType] = [.mp3, .wav]
    let url: URL

    init(url: URL) { self.url = url }

    init(configuration: ReadConfiguration) throws {
        throw CocoaError(.fileReadUnsupportedScheme)
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        try FileWrapper(url: url, options: [])
    }
}

enum TimeField: Hashable {
    case start, end
}

enum Timecode {
    static func editable(_ seconds: TimeInterval) -> String {
        let centiseconds = Int((seconds * 100).rounded())
        let minutes = centiseconds / 6000
        return String(format: "%02d:%02d.%02d", minutes, centiseconds / 100 % 60, centiseconds % 100)
    }

    static func ruler(_ seconds: TimeInterval, showingFractions: Bool) -> String {
        if showingFractions { return editable(seconds) }
        let whole = Int(seconds.rounded(.down))
        return String(format: "%d:%02d", whole / 60, whole % 60)
    }

    static func parse(_ text: String) -> TimeInterval? {
        let fields = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: ",", with: ".")
            .split(separator: ":", omittingEmptySubsequences: false)
        guard (1...3).contains(fields.count) else { return nil }
        var total = 0.0
        for (index, field) in fields.enumerated() {
            guard let value = Double(field), value.isFinite, value >= 0 else { return nil }
            if index < fields.count - 1 && value != value.rounded(.down) { return nil }
            if index > 0 && value >= 60 { return nil }
            total = total * 60 + value
        }
        return total.isFinite ? total : nil
    }
}
