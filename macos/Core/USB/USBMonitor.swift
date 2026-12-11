import Foundation
import IOKit
import IOKit.usb

/// Watches macOS IOKit USB attach/detach events with zero polling.
public final class USBDeviceMonitor: @unchecked Sendable {
    private var notificationPort: IONotificationPortRef?
    private var addedIterator: io_iterator_t = 0
    private var removedIterator: io_iterator_t = 0
    private let queue = DispatchQueue(label: "local.conduit.usb.monitor")
    private var debounceWorkItem: DispatchWorkItem?

    public var onUSBTopologyChanged: (@Sendable () -> Void)?

    public init() {}

    public func start() {
        queue.async { [weak self] in
            self?.setupNotifications()
        }
    }

    public func stop() {
        queue.async { [weak self] in
            guard let self else { return }
            self.debounceWorkItem?.cancel()
            if self.addedIterator != 0 {
                IOObjectRelease(self.addedIterator)
                self.addedIterator = 0
            }
            if self.removedIterator != 0 {
                IOObjectRelease(self.removedIterator)
                self.removedIterator = 0
            }
            if let port = self.notificationPort {
                IONotificationPortDestroy(port)
                self.notificationPort = nil
            }
        }
    }

    deinit {
        stop()
    }

    private func setupNotifications() {
        guard notificationPort == nil else { return }
        guard let port = IONotificationPortCreate(kIOMainPortDefault) else { return }
        notificationPort = port
        IONotificationPortSetDispatchQueue(port, queue)

        let unmanagedSelf = Unmanaged.passUnretained(self).toOpaque()

        if let matchDict = IOServiceMatching(kIOUSBDeviceClassName) {
            let addCallback: IOServiceMatchingCallback = { refcon, iterator in
                USBDeviceMonitor.drainIterator(iterator)
                guard let refcon else { return }
                let monitor = Unmanaged<USBDeviceMonitor>.fromOpaque(refcon).takeUnretainedValue()
                monitor.scheduleDebouncedNotify()
            }
            IOServiceAddMatchingNotification(
                port,
                kIOFirstMatchNotification,
                matchDict,
                addCallback,
                unmanagedSelf,
                &addedIterator
            )
            Self.drainIterator(addedIterator)
        }

        if let matchDictRemove = IOServiceMatching(kIOUSBDeviceClassName) {
            let removeCallback: IOServiceMatchingCallback = { refcon, iterator in
                USBDeviceMonitor.drainIterator(iterator)
                guard let refcon else { return }
                let monitor = Unmanaged<USBDeviceMonitor>.fromOpaque(refcon).takeUnretainedValue()
                monitor.scheduleDebouncedNotify()
            }
            IOServiceAddMatchingNotification(
                port,
                kIOTerminatedNotification,
                matchDictRemove,
                removeCallback,
                unmanagedSelf,
                &removedIterator
            )
            Self.drainIterator(removedIterator)
        }
    }

    private func scheduleDebouncedNotify() {
        debounceWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.onUSBTopologyChanged?()
        }
        debounceWorkItem = item
        queue.asyncAfter(deadline: .now() + 0.35, execute: item)
    }

    private static func drainIterator(_ iterator: io_iterator_t) {
        while case let service = IOIteratorNext(iterator), service != 0 {
            IOObjectRelease(service)
        }
    }
}
