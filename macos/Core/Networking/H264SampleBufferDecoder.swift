import AVFoundation
import CoreMedia
import Foundation

/// Converts H.264 Annex-B byte streams (SPS/PPS + IDR/P slices) into AVCC `CMSampleBuffer`s
/// for hardware-accelerated `VideoToolbox` / `AVSampleBufferDisplayLayer` rendering on Intel and Apple Silicon Macs.
public final class H264SampleBufferDecoder: @unchecked Sendable {
    private var spsData: Data?
    private var ppsData: Data?
    private var formatDescription: CMVideoFormatDescription?

    public init() {}

    public func reset() {
        spsData = nil
        ppsData = nil
        formatDescription = nil
    }

    public func processPacket(
        _ packet: VideoFramePacket,
        onFormatChanged: ((CGSize) -> Void)? = nil,
        onSampleBuffer: (CMSampleBuffer) -> Void
    ) {
        let nalUnits = Self.splitAnnexBNALUnits(packet.annexBData)
        guard !nalUnits.isEmpty else { return }

        var vclNals: [Data] = []
        var parametersUpdated = false

        for nal in nalUnits {
            guard let firstByte = nal.first else { continue }
            let nalType = firstByte & 0x1F
            if nalType == 7 {
                if spsData != nal {
                    spsData = nal
                    parametersUpdated = true
                }
            } else if nalType == 8 {
                if ppsData != nal {
                    ppsData = nal
                    parametersUpdated = true
                }
            } else if nalType >= 1 && nalType <= 5 {
                vclNals.append(nal)
            }
        }

        if parametersUpdated, let sps = spsData, let pps = ppsData {
            if let newDesc = Self.makeFormatDescription(sps: sps, pps: pps) {
                formatDescription = newDesc
                let dims = CMVideoFormatDescriptionGetDimensions(newDesc)
                if dims.width > 0, dims.height > 0 {
                    onFormatChanged?(CGSize(width: Int(dims.width), height: Int(dims.height)))
                }
            }
        }

        guard !vclNals.isEmpty, let desc = formatDescription else { return }

        var avccData = Data()
        for nal in vclNals {
            var lengthBE = UInt32(nal.count).bigEndian
            Swift.withUnsafeBytes(of: &lengthBE) { avccData.append(contentsOf: $0) }
            avccData.append(nal)
        }

        guard let blockBuffer = Self.makeBlockBuffer(from: avccData) else { return }
        var sampleBuffer: CMSampleBuffer?
        var timing = CMSampleTimingInfo(
            duration: CMTime.invalid,
            presentationTimeStamp: CMTime(value: CMTimeValue(packet.ptsUs), timescale: 1_000_000),
            decodeTimeStamp: CMTime.invalid
        )
        var sampleSize = avccData.count
        let status = CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault,
            dataBuffer: blockBuffer,
            formatDescription: desc,
            sampleCount: 1,
            sampleTimingEntryCount: 1,
            sampleTimingArray: &timing,
            sampleSizeEntryCount: 1,
            sampleSizeArray: &sampleSize,
            sampleBufferOut: &sampleBuffer
        )

        guard status == noErr, let sbuf = sampleBuffer else { return }
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sbuf, createIfNecessary: true) {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(
                dict,
                Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                Unmanaged.passUnretained(kCFBooleanTrue).toOpaque()
            )
        }
        onSampleBuffer(sbuf)
    }

    public static func splitAnnexBNALUnits(_ data: Data) -> [Data] {
        var units: [Data] = []
        let bytes = [UInt8](data)
        let count = bytes.count
        var i = 0
        var nalStart: Int?

        while i < count {
            let is4Byte = (i + 3 < count && bytes[i] == 0 && bytes[i + 1] == 0 && bytes[i + 2] == 0 && bytes[i + 3] == 1)
            let is3Byte = !is4Byte && (i + 2 < count && bytes[i] == 0 && bytes[i + 1] == 0 && bytes[i + 2] == 1)
            if is4Byte || is3Byte {
                if let start = nalStart, i > start {
                    units.append(Data(bytes[start..<i]))
                }
                i += is4Byte ? 4 : 3
                nalStart = i
            } else {
                i += 1
            }
        }
        if let start = nalStart, count > start {
            units.append(Data(bytes[start..<count]))
        } else if nalStart == nil && !bytes.isEmpty {
            units.append(data)
        }
        return units
    }

    private static func makeFormatDescription(sps: Data, pps: Data) -> CMVideoFormatDescription? {
        sps.withUnsafeBytes { spsRaw in
            pps.withUnsafeBytes { ppsRaw in
                guard let spsBase = spsRaw.bindMemory(to: UInt8.self).baseAddress,
                      let ppsBase = ppsRaw.bindMemory(to: UInt8.self).baseAddress else {
                    return nil
                }
                var pointers: [UnsafePointer<UInt8>] = [spsBase, ppsBase]
                var sizes: [Int] = [sps.count, pps.count]
                var desc: CMVideoFormatDescription?
                let status = CMVideoFormatDescriptionCreateFromH264ParameterSets(
                    allocator: kCFAllocatorDefault,
                    parameterSetCount: 2,
                    parameterSetPointers: &pointers,
                    parameterSetSizes: &sizes,
                    nalUnitHeaderLength: 4,
                    formatDescriptionOut: &desc
                )
                return status == noErr ? desc : nil
            }
        }
    }

    private static func makeBlockBuffer(from data: Data) -> CMBlockBuffer? {
        var blockBuffer: CMBlockBuffer?
        let status = CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault,
            memoryBlock: nil,
            blockLength: data.count,
            blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil,
            offsetToData: 0,
            dataLength: data.count,
            flags: 0,
            blockBufferOut: &blockBuffer
        )
        guard status == noErr, let buf = blockBuffer else { return nil }
        let replaceStatus = data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return OSStatus(-1) }
            return CMBlockBufferReplaceDataBytes(
                with: base,
                blockBuffer: buf,
                offsetIntoDestination: 0,
                dataLength: data.count
            )
        }
        return replaceStatus == noErr ? buf : nil
    }
}

/// Broadcasts decoded `CMSampleBuffer`s to one or more `AVSampleBufferDisplayLayer` instances
/// so inline views and Pop-Out windows never steal each other's layer or turn black.
@MainActor
public final class VideoDisplayBroadcaster {
    private let decoder = H264SampleBufferDecoder()
    private let layers = NSHashTable<AVSampleBufferDisplayLayer>.weakObjects()
    private var latestConfigPacket: VideoFramePacket?
    private var latestKeyframePacket: VideoFramePacket?

    public init() {}

    public func registerLayer(_ layer: AVSampleBufferDisplayLayer) {
        layer.videoGravity = .resizeAspect
        if !layers.contains(layer) {
            layers.add(layer)
        }
        replayLatestFrame(into: layer)
    }

    public func unregisterLayer(_ layer: AVSampleBufferDisplayLayer) {
        layers.remove(layer)
        layer.flushAndRemoveImage()
    }

    public func reset() {
        latestConfigPacket = nil
        latestKeyframePacket = nil
        decoder.reset()
        for layer in layers.allObjects {
            layer.flushAndRemoveImage()
        }
    }

    public func enqueuePacket(
        _ packet: VideoFramePacket,
        onFormatChanged: ((CGSize) -> Void)? = nil,
        onFrameDecoded: (() -> Void)? = nil
    ) {
        let nals = H264SampleBufferDecoder.splitAnnexBNALUnits(packet.annexBData)
        let hasConfigNal = (packet.flags & VideoFramePacket.flagConfig) != 0 ||
            nals.contains { (($0.first ?? 0) & 0x1F) == 7 || (($0.first ?? 0) & 0x1F) == 8 }
        let hasKeyframeNal = (packet.flags & VideoFramePacket.flagKeyframe) != 0 ||
            nals.contains { (($0.first ?? 0) & 0x1F) == 5 }

        if hasConfigNal {
            latestConfigPacket = packet
        }
        if hasKeyframeNal {
            latestKeyframePacket = packet
        }

        decoder.processPacket(
            packet,
            onFormatChanged: onFormatChanged,
            onSampleBuffer: { [weak self] sbuf in
                guard let self else { return }
                onFrameDecoded?()
                for layer in self.layers.allObjects {
                    if layer.status == .failed {
                        layer.flush()
                    }
                    layer.enqueue(sbuf)
                }
            }
        )
    }

    private func replayLatestFrame(into layer: AVSampleBufferDisplayLayer) {
        guard latestConfigPacket != nil || latestKeyframePacket != nil else { return }
        let tempDecoder = H264SampleBufferDecoder()
        if let cfg = latestConfigPacket {
            tempDecoder.processPacket(cfg) { sbuf in
                layer.enqueue(sbuf)
            }
        }
        if let key = latestKeyframePacket, key != latestConfigPacket {
            tempDecoder.processPacket(key) { sbuf in
                layer.enqueue(sbuf)
            }
        }
    }
}
