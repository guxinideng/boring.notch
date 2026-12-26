//
//  TrackpadActuator.swift
//  BoringNotchXPCHelper
//
//  直接驱动触控板的震动马达。
//  刘海窗口不会成为前台应用，NSHapticFeedbackManager 在这种状态下不可靠；
//  主应用又在沙盒里打不开马达，所以放在辅助程序里做。
//

import Foundation

final class TrackpadActuator: @unchecked Sendable {
    static let shared = TrackpadActuator()

    private typealias CreateList = @convention(c) () -> Unmanaged<CFArray>?
    private typealias GetDeviceID = @convention(c) (CFTypeRef, UnsafeMutablePointer<UInt64>) -> Int32
    private typealias CreateActuator = @convention(c) (UInt64) -> Unmanaged<CFTypeRef>?
    private typealias ActuatorCall = @convention(c) (CFTypeRef) -> Int32
    private typealias Actuate = @convention(c) (CFTypeRef, Int32, UInt32, Float, Float) -> Int32

    private struct API {
        let createList: CreateList
        let getDeviceID: GetDeviceID
        let createActuator: CreateActuator
        let open: ActuatorCall
        let close: ActuatorCall
        let actuate: Actuate

        init?() {
            guard let handle = dlopen(
                "/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport", RTLD_NOW)
            else { return nil }
            func load<T>(_ name: String, as type: T.Type) -> T? {
                dlsym(handle, name).map { unsafeBitCast($0, to: type) }
            }
            guard let createList = load("MTDeviceCreateList", as: CreateList.self),
                  let getDeviceID = load("MTDeviceGetDeviceID", as: GetDeviceID.self),
                  let createActuator = load("MTActuatorCreateFromDeviceID", as: CreateActuator.self),
                  let open = load("MTActuatorOpen", as: ActuatorCall.self),
                  let close = load("MTActuatorClose", as: ActuatorCall.self),
                  let actuate = load("MTActuatorActuate", as: Actuate.self)
            else { return nil }
            self.createList = createList
            self.getDeviceID = getDeviceID
            self.createActuator = createActuator
            self.open = open
            self.close = close
            self.actuate = actuate
        }
    }

    /// 震动力度：3 轻，4 中，6 重。
    private static let strength: Int32 = 4

    private let queue = DispatchQueue(label: "BoringNotchXPCHelper.trackpad", qos: .userInteractive)
    private lazy var api = API()
    private var openActuators: [CFTypeRef] = []
    private var closeWork: DispatchWorkItem?

    func tick(completion: @escaping (Bool) -> Void) {
        queue.async { completion(self.performTick()) }
    }

    private func performTick() -> Bool {
        guard let api else { return false }
        if openActuators.isEmpty { openAll(api) }
        var succeeded = false
        for actuator in openActuators where api.actuate(actuator, Self.strength, 0, 0, 0) == 0 {
            succeeded = true
        }
        if succeeded { scheduleClose() } else { closeAll() }
        return succeeded
    }

    private func openAll(_ api: API) {
        let devices = api.createList()?.takeRetainedValue() as? [AnyObject] ?? []
        for device in devices {
            var id: UInt64 = 0
            guard api.getDeviceID(device, &id) == 0,
                  let actuator = api.createActuator(id)?.takeRetainedValue(),
                  api.open(actuator) == 0
            else { continue }
            openActuators.append(actuator)
        }
    }

    /// 停下来就释放马达，不长期占用，以免影响系统自己的点按反馈。
    private func scheduleClose() {
        closeWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.closeAll() }
        closeWork = work
        queue.asyncAfter(deadline: .now() + 1, execute: work)
    }

    private func closeAll() {
        guard let api else { return }
        for actuator in openActuators { _ = api.close(actuator) }
        openActuators.removeAll()
    }
}
