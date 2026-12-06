import AudioToolbox
import Foundation

enum MP3FrameCopy {
    // MPEG Layer III's decoder latency, in addition to the encoder delay in the Xing/LAME tag.
    private static let decoderDelay: Int64 = 529

    static func write(_ clip: AudioClip, from start: Int64, to end: Int64, at destination: URL) throws {
        if start == 0 && end == clip.frames {
            try FileManager.default.copyItem(at: clip.url, to: destination)
            return
        }

        var input: AudioFileID?
        guard AudioFileOpenURL(clip.url as CFURL, .readPermission, kAudioFileMP3Type, &input) == noErr,
              let input else { throw ClipError.mp3FrameCopy }
        defer { AudioFileClose(input) }

        var packetCount: Int64 = 0
        var size = UInt32(MemoryLayout.size(ofValue: packetCount))
        guard AudioFileGetProperty(input, kAudioFilePropertyAudioDataPacketCount, &size, &packetCount) == noErr,
              packetCount > 0 else { throw ClipError.mp3FrameCopy }

        var timing = AudioFilePacketTableInfo()
        size = UInt32(MemoryLayout.size(ofValue: timing))
        let hasTiming = AudioFileGetProperty(input, kAudioFilePropertyPacketTableInfo, &size, &timing) == noErr
        let sourceDelay = hasTiming ? Int64(timing.mPrimingFrames) : 0

        let sourceHeader = try packetHeader(input, at: 0)
        guard sourceHeader.sampleRate == Int(clip.sampleRate) else { throw ClipError.mp3FrameCopy }

        let samples = sourceHeader.samples
        guard packetCount <= (Int64.max - decoderDelay) / samples, sourceDelay >= 0,
              end <= packetCount * samples - sourceDelay else { throw ClipError.mp3FrameCopy }

        let sourceStart = start + sourceDelay
        let sourceEnd = end + sourceDelay
        // Keep enough decoded history for overlap and synthesis at the cut.
        let warmupPackets: Int64 = samples == 1152 ? 1 : 2
        let firstPacket = max(0, sourceStart / samples - warmupPackets)
        let minimumEnd = firstPacket + (firstPacket == 0 ? 2 : 1)
        let wantedEnd = max(minimumEnd, (sourceEnd - 1 + decoderDelay) / samples + 1)
        let lastPacket = min(packetCount, wantedEnd)
        let needsTail = wantedEnd > packetCount
        let header = firstPacket == 0 ? sourceHeader : try packetHeader(input, at: firstPacket)
        guard header.sampleRate == sourceHeader.sampleRate, header.samples == samples else {
            throw ClipError.mp3FrameCopy
        }
        let primer = firstPacket == 0 ? nil : try makePrimer(input, firstPacket: firstPacket, header: header)
        let delay = sourceStart - firstPacket * samples + (primer == nil ? 0 : samples)
        let padding = lastPacket * samples - sourceEnd + (needsTail ? samples : 0)
        let outputPackets = lastPacket - firstPacket + (primer == nil ? 0 : 1) + (needsTail ? 1 : 0)
        guard (0...4095).contains(delay), (0...4095).contains(padding),
              let frameCount = UInt32(exactly: outputPackets) else { throw ClipError.mp3FrameCopy }

        guard FileManager.default.createFile(atPath: destination.path, contents: nil) else {
            throw ClipError.mp3FrameCopy
        }
        let output = try FileHandle(forWritingTo: destination)
        defer { try? output.close() }
        let tagFrame = header.emptyFrame()
        try output.write(contentsOf: tagFrame)

        var buffered = Data()
        var toc = [UInt64](repeating: 0, count: 100)
        var tocIndex = 0
        var packetsWritten: Int64 = 0
        var bytesWritten = UInt64(tagFrame.count)
        func recordPacket(length: Int) {
            while tocIndex < toc.count && Int64(tocIndex) * outputPackets / 100 <= packetsWritten {
                toc[tocIndex] = bytesWritten
                tocIndex += 1
            }
            packetsWritten += 1
            bytesWritten += UInt64(length)
        }

        if let primer {
            try output.write(contentsOf: primer)
            recordPacket(length: primer.count)
        }
        try readPackets(input, in: firstPacket..<lastPacket) { packet in
            buffered.append(contentsOf: packet)
            recordPacket(length: packet.count)
            if buffered.count >= 64 * 1024 {
                try output.write(contentsOf: buffered)
                buffered.removeAll(keepingCapacity: true)
            }
        }
        try output.write(contentsOf: buffered)
        if needsTail {
            let tail = header.emptyFrame()
            try output.write(contentsOf: tail)
            recordPacket(length: tail.count)
        }
        guard packetsWritten == outputPackets, tocIndex == toc.count,
              let byteCount = UInt32(exactly: bytesWritten) else { throw ClipError.mp3FrameCopy }

        var seekTable = toc.map { UInt8(min(255, $0 * 256 / bytesWritten)) }
        seekTable[0] = 0
        let tag = header.timingFrame(frames: frameCount, bytes: byteCount, seekTable: seekTable,
                                     delay: Int(delay), padding: Int(padding))
        try output.seek(toOffset: 0)
        try output.write(contentsOf: tag)
        try output.synchronize()
    }

    private static func packetHeader(_ input: AudioFileID, at index: Int64) throws -> FrameHeader {
        var header: FrameHeader?
        try readPackets(input, in: index..<(index + 1)) { packet in
            header = try FrameHeader(packet)
        }
        guard let header else { throw ClipError.mp3FrameCopy }
        return header
    }

    private static func makePrimer(_ input: AudioFileID, firstPacket: Int64, header: FrameHeader) throws -> Data {
        // Layer III can use main-data bytes from earlier frames. Copy enough of those bytes
        // into a silent frame so every retained source frame can decode with its reservoir.
        var reservoir = [UInt8]()
        let limit = header.samples == 1152 ? 511 : 255
        var index = firstPacket
        while index > 0 && reservoir.count < limit {
            index -= 1
            try readPackets(input, in: index..<(index + 1)) { packet in
                let previous = try FrameHeader(packet)
                let payload = packet.dropFirst(previous.dataOffset)
                reservoir.insert(contentsOf: payload.suffix(limit - reservoir.count), at: 0)
            }
        }
        var primer = header.emptyFrame()
        primer.replaceSubrange((primer.count - reservoir.count)..<primer.count, with: reservoir)
        return primer
    }

    private static func readPackets(
        _ input: AudioFileID, in range: Range<Int64>, use: (ArraySlice<UInt8>) throws -> Void
    ) throws {
        let batchSize = 64
        var bytes = [UInt8](repeating: 0, count: batchSize * 2048)
        var descriptions = [AudioStreamPacketDescription](repeating: .init(), count: batchSize)
        var position = range.lowerBound
        while position < range.upperBound {
            var byteCount = UInt32(bytes.count)
            var count = UInt32(min(Int64(batchSize), range.upperBound - position))
            let status = AudioFileReadPacketData(input, false, &byteCount, &descriptions, position, &count, &bytes)
            guard status == noErr, count > 0 else { throw ClipError.mp3FrameCopy }
            for description in descriptions.prefix(Int(count)) {
                let offset = description.mStartOffset
                let length = Int64(description.mDataByteSize)
                guard offset >= 0, length >= 4, offset <= Int64(byteCount) - length else {
                    throw ClipError.mp3FrameCopy
                }
                try use(bytes[Int(offset)..<Int(offset + length)])
            }
            position += Int64(count)
        }
    }
}

private struct FrameHeader {
    let bytes: [UInt8]
    let version: Int
    let sampleRate: Int
    let dataOffset: Int
    let tagOffset: Int

    var samples: Int64 { version == 3 ? 1152 : 576 }

    init(_ packet: ArraySlice<UInt8>) throws {
        let bytes = Array(packet.prefix(4))
        guard bytes.count == 4, bytes[0] == 0xff, bytes[1] & 0xe6 == 0xe2 else { throw ClipError.mp3FrameCopy }
        let version = Int(bytes[1] >> 3 & 3)
        let rate = Int(bytes[2] >> 2 & 3)
        guard version != 1, rate < 3 else { throw ClipError.mp3FrameCopy }
        let divisor = version == 3 ? 1 : (version == 2 ? 2 : 4)
        let mono = bytes[3] >> 6 == 3
        let sideInfo = version == 3 ? (mono ? 17 : 32) : (mono ? 9 : 17)
        let crcBytes = bytes[1] & 1 == 0 ? 2 : 0
        let dataOffset = 4 + crcBytes + sideInfo
        guard packet.count >= dataOffset else { throw ClipError.mp3FrameCopy }
        self.bytes = bytes
        self.version = version
        self.sampleRate = [44100, 48000, 32000][rate] / divisor
        self.dataOffset = dataOffset
        self.tagOffset = 4 + sideInfo
    }

    func emptyFrame() -> Data {
        let index: UInt8 = version == 0 ? 8 : 14
        let bitrate = version == 3 ? 320_000 : (version == 2 ? 160_000 : 64_000)
        let length = Int(samples / 8) * bitrate / sampleRate
        var frame = Data(repeating: 0, count: length)
        // Disable CRC and padding on the generated frames. The copied packets retain both.
        frame.replaceSubrange(0..<4, with: [bytes[0], bytes[1] | 1, (bytes[2] & 0x0c) | (index << 4), bytes[3]])
        return frame
    }

    func timingFrame(frames: UInt32, bytes: UInt32, seekTable: [UInt8], delay: Int, padding: Int) -> Data {
        var frame = emptyFrame()
        var xing = Data("Xing".utf8)
        for value in [UInt32(7), frames, bytes] {
            withUnsafeBytes(of: value.bigEndian) { xing.append(contentsOf: $0) }
        }
        xing.append(contentsOf: seekTable)
        let extensionStart = xing.count
        xing.append(contentsOf: "LAME3.100".utf8)
        xing.append(contentsOf: repeatElement(0, count: 25))
        xing[extensionStart + 21] = UInt8(delay >> 4)
        xing[extensionStart + 22] = UInt8((delay & 15) << 4 | padding >> 8)
        xing[extensionStart + 23] = UInt8(padding & 255)
        frame.replaceSubrange(tagOffset..<(tagOffset + xing.count), with: xing)
        let crcOffset = tagOffset + xing.count
        let crc = frame.prefix(crcOffset).reduce(UInt16(0)) { crc, byte in
            (0..<8).reduce(crc ^ UInt16(byte)) { value, _ in
                (value >> 1) ^ (value & 1 == 0 ? 0 : 0xa001)
            }
        }
        frame[crcOffset] = UInt8(crc >> 8)
        frame[crcOffset + 1] = UInt8(crc & 255)
        return frame
    }
}
