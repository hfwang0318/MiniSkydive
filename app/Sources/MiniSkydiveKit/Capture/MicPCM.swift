import AVFoundation
import Foundation

/// One converter per capture generation, confined to the sample queue.
final class MicPCM {
    private let targetFormat = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 24_000,
                                             channels: 1, interleaved: true)!
    private var converter: AVAudioConverter?
    private var monoSourceFormat: AVAudioFormat?
    private var activeInputFormat: AVAudioFormat?

    func convert(_ sample: CMSampleBuffer) -> Data? {
        guard sample.isValid, sample.dataReadiness == .ready, sample.numSamples > 0,
              let description = sample.formatDescription,
              let stream = CMAudioFormatDescriptionGetStreamBasicDescription(description) else { return nil }
        let f = stream.pointee
        guard f.mFormatID == kAudioFormatLinearPCM, f.mSampleRate.isFinite, f.mSampleRate > 0,
              f.mChannelsPerFrame > 0, f.mChannelsPerFrame <= 64, f.mFramesPerPacket == 1,
              f.mBytesPerFrame > 0, f.mBytesPerFrame <= 512, f.mBytesPerPacket == f.mBytesPerFrame,
              f.mBitsPerChannel > 0, f.mBitsPerChannel <= 64, sample.numSamples <= 1_048_576 else { return nil }
        let planes = f.mFormatFlags & kAudioFormatFlagIsNonInterleaved != 0 ? Int(f.mChannelsPerFrame) : 1
        let size = sample.numSamples * Int(f.mBytesPerFrame) * planes
        let bytesPerPlane = Int(f.mBytesPerFrame)
        let channelsPerPlane = Int(f.mChannelsPerFrame) / planes
        guard bytesPerPlane * 8 >= Int(f.mBitsPerChannel) * channelsPerPlane,
              let block = sample.dataBuffer, block.dataLength >= size else { return nil }

        // Fast path only for the exact wire format, including signedness and byte order.
        let flags = kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked
        if f.mSampleRate == 24_000, f.mChannelsPerFrame == 1, f.mBitsPerChannel == 16,
           f.mBytesPerFrame == 2, f.mFormatFlags == flags {
            if converter != nil {
                converter = nil
                activeInputFormat = nil
                monoSourceFormat = nil
            }
            var data = Data(count: size)
            let status = data.withUnsafeMutableBytes {
                CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: size, destination: $0.baseAddress!)
            }
            return status == noErr ? data : nil
        }
        let layout: AVAudioChannelLayout? = {
            var layoutSize = 0
            if let ptr = CMAudioFormatDescriptionGetChannelLayout(description, sizeOut: &layoutSize), layoutSize > 0 {
                return AVAudioChannelLayout(layout: ptr)
            }
            return f.mChannelsPerFrame > 2
                ? AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | f.mChannelsPerFrame)
                : nil
        }()
        guard let format = AVAudioFormat(streamDescription: stream, channelLayout: layout),
              let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(sample.numSamples))
        else { return nil }
        pcm.frameLength = pcm.frameCapacity
        guard CMSampleBufferCopyPCMDataIntoAudioBufferList(sample, at: 0, frameCount: Int32(sample.numSamples),
                                                          into: pcm.mutableAudioBufferList) == noErr else { return nil }
        return convert(pcm)
    }

    private func configureConverter(for input: AVAudioFormat) {
        converter = nil
        activeInputFormat = nil
        monoSourceFormat = nil
        // Apple Silicon VoiceProcessingIO and multi-channel audio interfaces expose >1 deinterleaved
        // Float32 channels without a channel layout; extract the active mono channel first.
        if input.channelCount > 1,
           input.commonFormat == .pcmFormatFloat32,
           !input.isInterleaved,
           let mono = AVAudioFormat(standardFormatWithSampleRate: input.sampleRate, channels: 1),
           let conv = AVAudioConverter(from: mono, to: targetFormat) {
            activeInputFormat = input
            monoSourceFormat = mono
            converter = conv
            return
        }
        if let conv = AVAudioConverter(from: input, to: targetFormat) {
            if input.channelCount > 1 {
                conv.channelMap = [0]
            }
            activeInputFormat = input
            monoSourceFormat = nil
            converter = conv
        }
    }

    func convert(_ inputBuffer: AVAudioPCMBuffer) -> Data? {
        guard inputBuffer.frameLength > 0, inputBuffer.format.sampleRate.isFinite,
              inputBuffer.format.sampleRate > 0, inputBuffer.format.channelCount > 0 else { return nil }
        if converter == nil || activeInputFormat != inputBuffer.format {
            configureConverter(for: inputBuffer.format)
        }
        guard let converter else { return nil }

        var source = inputBuffer
        if let monoFmt = monoSourceFormat,
           let src = inputBuffer.floatChannelData,
           inputBuffer.frameLength > 0,
           let monoBuf = AVAudioPCMBuffer(pcmFormat: monoFmt, frameCapacity: inputBuffer.frameLength),
           let dst = monoBuf.floatChannelData {
            monoBuf.frameLength = inputBuffer.frameLength
            let chCount = Int(inputBuffer.format.channelCount)
            let frameLen = Int(inputBuffer.frameLength)
            // Pick channel 0 when active, or automatically select the loudest non-zero channel
            var bestCh = 0
            var bestPeak: Float = 0
            let probeCount = min(frameLen, 128)
            for c in 0..<max(1, chCount) {
                var peak: Float = 0
                for i in 0..<probeCount {
                    let v = abs(src[c][i])
                    if v > peak { peak = v }
                }
                if peak > bestPeak {
                    bestPeak = peak
                    bestCh = c
                    if c == 0 && peak > 1e-5 { break }
                }
            }
            memcpy(dst[0], src[bestCh], frameLen * MemoryLayout<Float>.size)
            source = monoBuf
        }

        let ratio = targetFormat.sampleRate / max(1.0, source.format.sampleRate)
        let frames = ceil(Double(source.frameLength) * ratio)
        guard frames <= 1_048_576 else { return nil }
        let capacity = AVAudioFrameCount(max(256, Int(frames) + 64))
        guard let outBuffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: capacity) else { return nil }

        var supplied = false
        var convError: NSError?
        let status = converter.convert(to: outBuffer, error: &convError) { _, outStatus in
            if supplied {
                outStatus.pointee = .noDataNow
                return nil
            }
            supplied = true
            outStatus.pointee = .haveData
            return source
        }

        guard status != .error, convError == nil, outBuffer.frameLength > 0,
              let channelPtr = outBuffer.int16ChannelData?[0] else {
            return nil
        }

        let sampleCount = Int(outBuffer.frameLength)
        let byteCount = sampleCount * MemoryLayout<Int16>.size
        return Data(bytes: channelPtr, count: byteCount)
    }
}

struct MicPackets {
    private var pending = Data()

    mutating func append(_ pcm: Data) -> [(Data, Float)] {
        pending.append(pcm)
        var packets: [(Data, Float)] = []
        var offset = pending.startIndex
        while pending.endIndex - offset >= 1920 {
            let packet = pending.subdata(in: offset ..< (offset + 1920))
            offset += 1920
            var power = 0.0
            packet.withUnsafeBytes { bytes in
                var i = 0
                while i + 1 < bytes.count {
                    let sample = Double(Int16(bitPattern: UInt16(bytes[i]) | (UInt16(bytes[i + 1]) << 8))) / 32768.0
                    power += sample * sample
                    i += 2
                }
            }
            packets.append((packet, Float(min(1, sqrt(power / 960) * 6.5))))
        }
        if offset > pending.startIndex {
            pending = offset < pending.endIndex ? pending.subdata(in: offset ..< pending.endIndex) : Data()
        }
        return packets
    }
}

/// AVCapture invokes its delegate on sampleQueue. A voice tap must copy its borrowed buffers
/// before returning. Bound the outstanding work across both conversion and delivery.
final class MicSamples: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate {
    let queue = DispatchQueue(label: "ai.miniskydive.mic.samples", qos: .userInitiated)
    private let slots = DispatchSemaphore(value: 4)
    private let converter = MicPCM()
    private let deliver: (Data?, TimeInterval) -> Void
    private let control: DispatchQueue

    init(control: DispatchQueue, deliver: @escaping (Data?, TimeInterval) -> Void) {
        self.control = control
        self.deliver = deliver
    }

    private func finish(_ data: Data?, at time: TimeInterval) {
        control.async { [self] in
            defer { slots.signal() }
            deliver(data, time)
        }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        guard slots.wait(timeout: .now()) == .success else { return }
        let time = ProcessInfo.processInfo.systemUptime
        finish(converter.convert(sampleBuffer), at: time)
    }

    func voice(_ buffer: AVAudioPCMBuffer) {
        guard slots.wait(timeout: .now()) == .success else { return }
        let time = ProcessInfo.processInfo.systemUptime
        guard buffer.frameLength > 0,
              let copy = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: buffer.frameLength)
        else { finish(nil, at: time); return }
        copy.frameLength = buffer.frameLength
        let source = UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList)
        let target = UnsafeMutableAudioBufferListPointer(copy.mutableAudioBufferList)
        guard source.count == target.count else { finish(nil, at: time); return }
        for (src, dst) in zip(source, target) {
            guard let from = src.mData, let to = dst.mData, src.mDataByteSize >= dst.mDataByteSize
            else { finish(nil, at: time); return }
            memcpy(to, from, Int(dst.mDataByteSize))
        }
        queue.async { [self] in finish(converter.convert(copy), at: time) }
    }
}
