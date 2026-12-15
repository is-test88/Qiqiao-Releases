import Foundation
import IOKit.hid

@MainActor final class WheelDeviceMonitor {
  private var session: Session?

  func start(
    collectSamples: Bool,
    onChange: @escaping @MainActor ([WheelDevice]) -> Void,
    onSample: @escaping @MainActor (UInt64, UInt64, Bool) -> Void
  ) -> Bool {
    stop()
    var timebase = mach_timebase_info_data_t()
    guard mach_timebase_info(&timebase) == KERN_SUCCESS, timebase.denom > 0, timebase.numer > 0
    else { return false }
    let manager = IOHIDManagerCreate(kCFAllocatorDefault, 0)
    IOHIDManagerSetDeviceMatching(manager, [
      kIOHIDDeviceUsagePageKey: kHIDPage_GenericDesktop,
      kIOHIDDeviceUsageKey: kHIDUsage_GD_Mouse,
    ] as CFDictionary)
    IOHIDManagerSetInputValueMatchingMultiple(manager, [
      [kIOHIDElementUsagePageKey: kHIDPage_GenericDesktop, kIOHIDElementUsageKey: kHIDUsage_GD_Wheel],
      [kIOHIDElementUsagePageKey: kHIDPage_Consumer, kIOHIDElementUsageKey: kHIDUsage_Csmr_ACPan],
    ] as CFArray)

    let current = Session(manager, timebase: timebase)
    let context = Unmanaged.passUnretained(current).toOpaque()
    let refresh: IOHIDDeviceCallback = { context, _, _, _ in
      guard let context else { return }
      let current = Unmanaged<Session>.fromOpaque(context).takeUnretainedValue()
      MainActor.assumeIsolated { current.scheduleRefresh() }
    }
    IOHIDManagerRegisterDeviceMatchingCallback(manager, refresh, context)
    IOHIDManagerRegisterDeviceRemovalCallback(manager, refresh, context)
    if collectSamples {
      IOHIDManagerRegisterInputValueCallback(manager, { context, result, _, value in
        guard let context, result == kIOReturnSuccess else { return }
        let element = IOHIDValueGetElement(value)
        let horizontal: Bool
        switch (Int(IOHIDElementGetUsagePage(element)), Int(IOHIDElementGetUsage(element))) {
        case (kHIDPage_GenericDesktop, kHIDUsage_GD_Wheel): horizontal = false
        case (kHIDPage_Consumer, kHIDUsage_Csmr_ACPan): horizontal = true
        default: return
        }
        guard IOHIDValueGetIntegerValue(value) != 0 else { return }
        let device = ObjectIdentifier(IOHIDElementGetDevice(element))
        let ticks = IOHIDValueGetTimeStamp(value)
        let current = Unmanaged<Session>.fromOpaque(context).takeUnretainedValue()
        MainActor.assumeIsolated { current.sample(device, ticks: ticks, horizontal: horizontal) }
      }, context)
    }
    IOHIDManagerSetDispatchQueue(manager, .main)
    // Keep the manager and callback context alive until the last callback has drained.
    IOHIDManagerSetCancelHandler(manager) {
      MainActor.assumeIsolated { current.manager = nil }
    }
    let result = IOHIDManagerOpen(manager, 0)
    IOHIDManagerActivate(manager)
    guard result == kIOReturnSuccess else {
      current.cancel()
      return false
    }
    session = current
    current.onChange = onChange
    current.onSample = onSample
    current.refresh()
    return true
  }

  func stop() {
    session?.cancel()
    session = nil
  }

  isolated deinit { stop() }

  @MainActor private final class Session {
    var manager: IOHIDManager?
    var onChange: (@MainActor ([WheelDevice]) -> Void)?
    var onSample: (@MainActor (UInt64, UInt64, Bool) -> Void)?
    private let timebase: mach_timebase_info_data_t
    private var connections = [ObjectIdentifier: UInt64]()
    private var reported: Set<UInt64>?
    private var refreshing = false

    init(_ manager: IOHIDManager, timebase: mach_timebase_info_data_t) {
      self.manager = manager
      self.timebase = timebase
    }

    func cancel() {
      onChange = nil
      onSample = nil
      connections.removeAll()
      guard let manager else { return }
      IOHIDManagerCancel(manager)
      IOHIDManagerClose(manager, 0)
    }

    // A matching burst can invoke one callback per device. Read the settled set once.
    func scheduleRefresh() {
      guard onChange != nil, !refreshing else { return }
      // Invalidate queued scroll samples before yielding to the next run loop turn.
      refreshing = true
      reported = nil
      onChange?([])
      DispatchQueue.main.async { [weak self] in
        guard let self else { return }
        refreshing = false
        refresh()
      }
    }

    func refresh() {
      guard let manager, let onChange else { return }
      var next = [ObjectIdentifier: UInt64]()
      var devices = [UInt64: WheelDevice]()
      if let set = IOHIDManagerCopyDevices(manager), CFSetGetCount(set) > 0 {
        var pointers = [UnsafeRawPointer?](repeating: nil, count: CFSetGetCount(set))
        CFSetGetValues(set, &pointers)
        defer { withExtendedLifetime(set) {} }
        for case let pointer? in pointers {
          let device = Unmanaged<IOHIDDevice>.fromOpaque(pointer).takeUnretainedValue()
          let service = IOHIDDeviceGetService(device)
          var id: UInt64 = 0
          guard service != 0, IORegistryEntryGetRegistryEntryID(service, &id) == KERN_SUCCESS,
            id != 0 else { continue }
          next[ObjectIdentifier(device)] = id
          guard devices[id] == nil else { continue }
          func number(_ key: String) -> Int {
            (IOHIDDeviceGetProperty(device, key as CFString) as? NSNumber)?.intValue ?? 0
          }
          func string(_ key: String) -> String {
            IOHIDDeviceGetProperty(device, key as CFString) as? String ?? ""
          }
          devices[id] = WheelDevice(
            connection: id, vendor: number(kIOHIDVendorIDKey), product: number(kIOHIDProductIDKey),
            transport: string(kIOHIDTransportKey), name: string(kIOHIDProductKey))
        }
      }
      connections = next
      let ids = Set(devices.keys)
      guard ids != reported else { return }
      reported = ids
      onChange(ids.sorted().compactMap { devices[$0] })
    }

    func sample(_ device: ObjectIdentifier, ticks: UInt64, horizontal: Bool) {
      guard !refreshing, let id = connections[device], ticks != 0, let onSample else { return }
      let product = ticks.multipliedFullWidth(by: UInt64(timebase.numer))
      let divisor = UInt64(timebase.denom)
      guard product.high < divisor else { return }
      let ns = divisor.dividingFullWidth(product).quotient
      onSample(id, ns, horizontal)
    }
  }
}
