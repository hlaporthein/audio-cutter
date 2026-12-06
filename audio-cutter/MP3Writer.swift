import AVFoundation
import Foundation

enum MP3Writer {
    private static let sampleRates: [Int32] = [8000, 11025, 12000, 16000, 22050, 24000, 32000, 44100, 48000]

    static func outputSampleRate(for input: Double) -> Int32 {
        sampleRates.min { abs(Double($0) - input) < abs(Double($1) - input) } ?? 44100
    }

    static func bitrates(for sampleRate: Int32) -> [Int32] {
        let version: Int32 = sampleRate >= 32000 ? 1 : (sampleRate >= 16000 ? 0 : 2)
        return (1...14).map { lame_get_bitrate(version, $0) }.filter { $0 > 0 }
    }

    static func write(
        from file: AVAudioFile, frameCount: AVAudioFramePosition, bitrate: Int32?, to url: URL
    ) throws {
        guard let encoder = lame_init() else { throw ClipError.mp3Encoding }
        defer { lame_close(encoder) }

        let format = file.processingFormat
        let channels = Int32(format.channelCount)
        // At 32 kbps, a higher sample rate leaves too little room for the gapless timing frame.
        let sampleRate = bitrate == 32 ? min(format.sampleRate, 12_000) : format.sampleRate
        let outputRate = outputSampleRate(for: sampleRate)
        guard format.sampleRate <= Double(Int32.max),
              lame_set_out_samplerate(encoder, outputRate) == 0,
              lame_set_in_samplerate(encoder, Int32(format.sampleRate.rounded())) == 0,
              lame_set_num_channels(encoder, channels) == 0,
              lame_set_mode(encoder, channels == 1 ? MONO : JOINT_STEREO) == 0,
              lame_set_quality(encoder, 2) == 0,
              configureQuality(encoder, bitrate: bitrate, outputRate: outputRate),
              lame_init_params(encoder) == 0,
              FileManager.default.createFile(atPath: url.path, contents: nil) else {
            throw ClipError.mp3Encoding
        }

        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        var output = [UInt8](repeating: 0, count: 32_768)
        let capacity = Int32(output.count)
        try AudioProcessing.stream(from: file, frameCount: frameCount) { buffer in
            guard let samples = buffer.floatChannelData else { throw ClipError.bufferUnavailable }
            let right = channels == 1 ? samples[0] : samples[1]
            let written = lame_encode_buffer_ieee_float(
                encoder, samples[0], right, Int32(buffer.frameLength), &output, capacity
            )
            try writeBytes(written, from: output, to: handle)
        }
        let flushed = lame_encode_flush(encoder, &output, capacity)
        try writeBytes(flushed, from: output, to: handle)

        // Replace the reserved frame with the duration, seek table and gapless playback information.
        let tagSize = lame_get_lametag_frame(encoder, &output, output.count)
        guard tagSize > 0, tagSize <= output.count else { throw ClipError.mp3Encoding }
        try handle.seek(toOffset: 0)
        try writeBytes(Int32(tagSize), from: output, to: handle)
    }

    private static func configureQuality(_ encoder: OpaquePointer, bitrate: Int32?, outputRate: Int32) -> Bool {
        if let bitrate, let nearest = bitrates(for: outputRate).min(by: { abs($0 - bitrate) < abs($1 - bitrate) }) {
            return lame_set_VBR(encoder, vbr_off) == 0 && lame_set_brate(encoder, nearest) == 0
        }
        return lame_set_VBR(encoder, vbr_default) == 0 && lame_set_VBR_q(encoder, 2) == 0
    }

    private static func writeBytes(_ length: Int32, from bytes: [UInt8], to handle: FileHandle) throws {
        guard length >= 0, length <= bytes.count else { throw ClipError.mp3Encoding }
        if length > 0 {
            try handle.write(contentsOf: Data(bytes.prefix(Int(length))))
        }
    }
}
