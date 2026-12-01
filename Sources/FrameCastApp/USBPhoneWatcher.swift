import Foundation
import IOKit

/// Watches the USB bus, which notices an unplugged phone even when the capture system does not.
final class USBPhoneWatcher {
    private static let deviceClass = "IOUSBHostDevice"
    private static let appleVendorID = 0x05AC
    /// The USB product IDs Apple uses for iPhones, iPads and iPods.
    private static let phoneProductIDs = 0x1290...0x12AF

    private let port = IONotificationPortCreate(kIOMainPortDefault)
    private var iterators: [io_iterator_t] = []
    private let onChange: () -> Void

    /// Calls `onChange` on the main thread whenever any USB device comes or goes.
    init(onChange: @escaping () -> Void) {
        self.onChange = onChange
        IONotificationPortSetDispatchQueue(port, .main)
        let callback: IOServiceMatchingCallback = { context, iterator in
            USBPhoneWatcher.drain(iterator)
            guard let context else { return }
            Unmanaged<USBPhoneWatcher>.fromOpaque(context).takeUnretainedValue().onChange()
        }
        let context = Unmanaged.passUnretained(self).toOpaque()
        for event in [kIOFirstMatchNotification, kIOTerminatedNotification] {
            var iterator: io_iterator_t = 0
            let result = IOServiceAddMatchingNotification(port, event, IOServiceMatching(Self.deviceClass),
                                                          callback, context, &iterator)
            guard result == KERN_SUCCESS else {
                NSLog("FrameCast: USB watcher failed: %d", result)
                continue
            }
            // Notifications only start once the devices already there have been read.
            Self.drain(iterator)
            iterators.append(iterator)
        }
    }

    deinit {
        iterators.forEach { IOObjectRelease($0) }
        IONotificationPortDestroy(port)
    }

    private static func drain(_ iterator: io_iterator_t) {
        while case let service = IOIteratorNext(iterator), service != 0 { IOObjectRelease(service) }
    }

    /// iPhones and iPads plugged in right now.
    static var phoneCount: Int { connectedKinds.values.reduce(0, +) }

    /// How many iPhones and iPads are plugged in right now.
    static var connectedKinds: [DeviceKind: Int] {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(deviceClass), &iterator) == KERN_SUCCESS else {
            return [:]
        }
        defer { IOObjectRelease(iterator) }
        var counts: [DeviceKind: Int] = [:]
        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            guard number("idVendor", of: service) == appleVendorID,
                  let product = number("idProduct", of: service), phoneProductIDs.contains(product) else { continue }
            let name = IORegistryEntryCreateCFProperty(service, "USB Product Name" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? String
            counts[DeviceKind.forUSB(productID: product, productName: name) ?? .iPhone, default: 0] += 1
        }
        return counts
    }

    private static func number(_ key: String, of service: io_service_t) -> Int? {
        IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? Int
    }
}
