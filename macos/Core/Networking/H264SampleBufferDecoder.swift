import AppKit
import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import VideoToolbox

/// Decodes H.264 Annex-B byte streams (SPS/PPS + IDR/P slices) via macOS `VideoToolbox`
/// hardware decoding into `CGImage`s for low-overhead rendering on Intel and Apple Silicon Macs.
public final class H264SampleBufferDecoder: @unchecked Sendable {
    private var spsData: Data?
    private var ppsData: Data?
    private var formatDescription: CMVideoFormatDescription?
    private var decompressionSession: VTDecompressionSession?

    public init() {}

    deinit {
        if let session = decompressionSession {
            VTDecompressionSessionInvalidate(session)
        }
    }

    public func reset() {
        spsData = nil
        ppsData = nil
        formatDescription = nil
        if let session = decompressionSession {
            VTDecompressionSessionInvalidate(session)
            decompressionSession = nil
        }
    }

    public func decodePacketToImage(
        _ packet: VideoFramePacket,
        onFormatChanged: ((CGSize) -> Void)? = nil,
        onDecodedImage: (CGImage) -> Void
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
                if let oldSession = decompressionSession {
                    VTDecompressionSessionInvalidate(oldSession)
                    decompressionSession = nil
                }
                decompressionSession = Self.makeDecompressionSession(for: newDesc)
                let dims = CMVideoFormatDescriptionGetDimensions(newDesc)
                if dims.width > 0, dims.height > 0 {
                    onFormatChanged?(CGSize(width: Int(dims.width), height: Int(dims.height)))
                }
            }
        }

        guard !vclNals.isEmpty,
              let desc = formatDescription,
              let session = decompressionSession else {
            return
        }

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

        var flagsOut = VTDecodeInfoFlags()
        var decodedCG: CGImage?
        var callbackStatus: OSStatus = noErr
        let decodeStatus = VTDecompressionSessionDecodeFrame(
            session,
            sampleBuffer: sbuf,
            flags: [],
            infoFlagsOut: &flagsOut
        ) { cbStatus, _, imageBuffer, _, _ in
            callbackStatus = cbStatus
            guard cbStatus == noErr, let pixelBuffer = imageBuffer else { return }
            var cg: CGImage?
            VTCreateCGImageFromCVPixelBuffer(pixelBuffer, options: nil, imageOut: &cg)
            decodedCG = cg
        }

        if decodeStatus == kVTInvalidSessionErr || callbackStatus == kVTInvalidSessionErr {
            if let fresh = Self.makeDecompressionSession(for: desc) {
                VTDecompressionSessionInvalidate(session)
                decompressionSession = fresh
                decodedCG = nil
                VTDecompressionSessionDecodeFrame(
                    fresh,
                    sampleBuffer: sbuf,
                    flags: [],
                    infoFlagsOut: &flagsOut
                ) { cbStatus, _, imageBuffer, _, _ in
                    guard cbStatus == noErr, let pixelBuffer = imageBuffer else { return }
                    var cg: CGImage?
                    VTCreateCGImageFromCVPixelBuffer(pixelBuffer, options: nil, imageOut: &cg)
                    decodedCG = cg
                }
            }
        }

        if let decodedCG {
            onDecodedImage(decodedCG)
        }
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

    private static func makeDecompressionSession(for desc: CMVideoFormatDescription) -> VTDecompressionSession? {
        let attrs: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA
        ]
        var session: VTDecompressionSession?
        let status = VTDecompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            formatDescription: desc,
            decoderSpecification: nil,
            imageBufferAttributes: attrs as CFDictionary,
            outputCallback: nil,
            decompressionSessionOut: &session
        )
        guard status == noErr, let created = session else { return nil }
        VTSessionSetProperty(created, key: kVTDecompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        return created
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

/// Broadcasts hardware-decoded `CGImage` frames across any number of inline views and pop-out windows.
/// Because each view simply sets `layer.contents = cgImage`, pop-out windows never steal frames or turn black.
@MainActor
public final class VideoDisplayBroadcaster {
    private let decoder = H264SampleBufferDecoder()
    private let decodeQueue = DispatchQueue(label: "local.conduit.h264.decode")
    private let layers = NSHashTable<CALayer>.weakObjects()
    private var generation: UInt64 = 0
    public private(set) var latestImage: CGImage?

    public init() {}

    public func registerLayer(_ layer: CALayer) {
        layer.contentsGravity = .resizeAspect
        if !layers.contains(layer) {
            layers.add(layer)
        }
        if let img = latestImage {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.contents = img
            CATransaction.commit()
        }
    }

    public func unregisterLayer(_ layer: CALayer) {
        layers.remove(layer)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.contents = nil
        CATransaction.commit()
    }

    public func reset() {
        generation &+= 1
        latestImage = nil
        decodeQueue.async { [decoder] in
            decoder.reset()
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for layer in layers.allObjects {
            layer.contents = nil
        }
        CATransaction.commit()
    }

    public func snapshotPNGData() -> Data? {
        guard let cg = latestImage else { return nil }
        let rep = NSBitmapImageRep(cgImage: cg)
        return rep.representation(using: .png, properties: [:])
    }

    public func enqueuePacket(
        _ packet: VideoFramePacket,
        onFormatChanged: ((CGSize) -> Void)? = nil,
        onFrameDecoded: (() -> Void)? = nil
    ) {
        let dec = decoder
        let gen = generation
        decodeQueue.async { [weak self] in
            dec.decodePacketToImage(
                packet,
                onFormatChanged: { newSize in
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.generation == gen else { return }
                        onFormatChanged?(newSize)
                    }
                },
                onDecodedImage: { cgImage in
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.generation == gen else { return }
                        self.latestImage = cgImage
                        CATransaction.begin()
                        CATransaction.setDisableActions(true)
                        for layer in self.layers.allObjects {
                            layer.contents = cgImage
                        }
                        CATransaction.commit()
                        onFrameDecoded?()
                    }
                }
            )
        }
    }
}
