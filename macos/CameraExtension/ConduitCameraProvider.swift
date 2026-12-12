import CoreMediaIO
import CoreVideo
import Foundation

/// CoreMediaIO Camera System Extension (`CMIOExtensionProvider`) scaffold for Conduit.
///
/// Requires a paid Apple Developer Team ID provisioning profile with
/// `com.apple.developer.system-extension.install` and matching App Group container
/// before activating via `OSSystemExtensionManager` on macOS 12.3+.
@available(macOS 12.3, *)
final class ConduitCameraProviderSource: NSObject, CMIOExtensionProviderSource {
    private(set) var provider: CMIOExtensionProvider?
    private let deviceSource: ConduitCameraDeviceSource

    init(clientQueue: DispatchQueue?) {
        self.deviceSource = ConduitCameraDeviceSource(localizedName: "Conduit Android Camera")
        super.init()
        let provider = CMIOExtensionProvider(source: self, clientQueue: clientQueue)
        self.provider = provider
        try? provider.addDevice(deviceSource.device)
    }

    var availableProperties: Set<CMIOExtensionProperty> {
        [.providerManufacturer]
    }

    func providerProperties(forProperties properties: Set<CMIOExtensionProperty>) throws -> CMIOExtensionProviderProperties {
        let props = CMIOExtensionProviderProperties(dictionary: [:])
        if properties.contains(.providerManufacturer) {
            props.manufacturer = "Conduit"
        }
        return props
    }

    func setProviderProperties(_ providerProperties: CMIOExtensionProviderProperties) throws {}

    func connect(to client: CMIOExtensionClient) throws {}

    func disconnect(from client: CMIOExtensionClient) {}
}

@available(macOS 12.3, *)
final class ConduitCameraDeviceSource: NSObject, CMIOExtensionDeviceSource {
    let device: CMIOExtensionDevice
    private let streamSource: ConduitCameraStreamSource

    init(localizedName: String) {
        let deviceID = UUID(uuidString: "A78D2192-2A47-4B8F-9A41-91F1205C1101")!
        self.streamSource = ConduitCameraStreamSource(localizedName: "Conduit Video Stream")
        let device = CMIOExtensionDevice(
            localizedName: localizedName,
            deviceID: deviceID,
            legacyDeviceID: nil,
            source: nil
        )
        self.device = device
        super.init()
    }

    var availableProperties: Set<CMIOExtensionProperty> {
        [.deviceTransportType, .deviceModel]
    }

    func deviceProperties(forProperties properties: Set<CMIOExtensionProperty>) throws -> CMIOExtensionDeviceProperties {
        let props = CMIOExtensionDeviceProperties(dictionary: [:])
        if properties.contains(.deviceTransportType) {
            props.transportType = kIOAudioDeviceTransportTypeVirtual
        }
        if properties.contains(.deviceModel) {
            props.model = "Conduit Virtual Camera"
        }
        return props
    }

    func setDeviceProperties(_ deviceProperties: CMIOExtensionDeviceProperties) throws {}
}

@available(macOS 12.3, *)
final class ConduitCameraStreamSource: NSObject, CMIOExtensionStreamSource {
    let localizedName: String
    private var formatDesc: CMVideoFormatDescription?

    init(localizedName: String) {
        self.localizedName = localizedName
        super.init()
        CMVideoFormatDescriptionCreate(
            allocator: kCFAllocatorDefault,
            codecType: kCMPixelFormat_32BGRA,
            width: 1280,
            height: 720,
            extensions: nil,
            formatDescriptionOut: &formatDesc
        )
    }

    var formats: [CMIOExtensionStreamFormat] {
        guard let desc = formatDesc else { return [] }
        return [
            CMIOExtensionStreamFormat(
                formatDescription: desc,
                maxFrameDuration: CMTime(value: 1, timescale: 30),
                minFrameDuration: CMTime(value: 1, timescale: 30),
                validFrameDurations: nil
            )
        ]
    }

    var availableProperties: Set<CMIOExtensionProperty> {
        [.streamActiveFormatIndex, .streamFrameDuration]
    }

    func streamProperties(forProperties properties: Set<CMIOExtensionProperty>) throws -> CMIOExtensionStreamProperties {
        let props = CMIOExtensionStreamProperties(dictionary: [:])
        if properties.contains(.streamActiveFormatIndex) {
            props.activeFormatIndex = 0
        }
        if properties.contains(.streamFrameDuration) {
            props.frameDuration = CMTime(value: 1, timescale: 30)
        }
        return props
    }

    func setStreamProperties(_ streamProperties: CMIOExtensionStreamProperties) throws {}

    func authorizedToStartStream(for client: CMIOExtensionClient) -> Bool {
        true
    }

    func startStream() throws {
        // Connect to Conduit App Group / Mach IPC frame ring buffer when running signed.
    }

    func stopStream() throws {}
}
