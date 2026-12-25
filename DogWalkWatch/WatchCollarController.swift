import Foundation
import Observation
import DogWalkCore
import Security
@preconcurrency import CoreBluetooth

/// A watch may only start/stop its own walk. The iPhone owns the file transfer channel.
@MainActor @Observable
final class WatchCollarController: NSObject, @preconcurrency CBCentralManagerDelegate, @preconcurrency CBPeripheralDelegate {
    private static let service = CBUUID(string: CollarProtocol.serviceUUIDString)
    private static let remote = CBUUID(string: WatchCollarLink.remoteUUID)
    private let defaults = UserDefaults.standard
    private let stateKey = "collar.watch.control.v1"
    private struct Request: Codable, Equatable {
        let device: String
        let walk: UUID
        var stop: Bool
        var dog: UUID?
    }
    private struct State: Codable {
        var device: String?
        var dog: UUID?
        var active: Request?
        var lastEnded: Request?
        var stops: [Request] = []
    }
    private var state = State() {
        didSet { defaults.set(try? JSONEncoder().encode(state), forKey: stateKey) }
    }
    private var central: CBCentralManager?
    private var target: CBPeripheral?
    private var sending: Request?
    private var timeout: Task<Void, Never>?
    private var skipped: Set<UUID> = []
    private var attempts = 0
    private var confirmed: UUID?
    var needsRetry: Bool { next != nil && next?.walk != confirmed || next?.stop == true }
    var confirmedRecording: Bool { state.active != nil && state.active?.walk == confirmed }
    private(set) var message: String?
    private var next: Request? { state.stops.first ?? state.active }

    override init() {
        super.init()
        if let data = defaults.data(forKey: stateKey), let saved = try? JSONDecoder().decode(State.self, from: data) {
            state = saved
        }
    }

    private func query(_ device: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "DogWalk.watch.collar", kSecAttrAccount as String: device]
    }

    private func key(_ device: String) -> Data? {
        var q = query(device)
        q[kSecReturnData as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &result) == errSecSuccess else { return nil }
        return result as? Data
    }

    func configure(device: String?, dog: String?, grant: Data?) {
        let previous = state.device
        if let device, let grant, grant.count == 32 {
            if key(device) != grant {
                let q = query(device)
                let attrs: [String: Any] = [kSecValueData as String: grant,
                    kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
                let status = SecItemUpdate(q as CFDictionary, attrs as CFDictionary)
                if status == errSecItemNotFound {
                    SecItemAdd(q.merging(attrs) { _, new in new } as CFDictionary, nil)
                }
                guard key(device) == grant else { message = "项圈授权保存失败"; return }
            }
            state.device = device
            state.dog = dog.flatMap(UUID.init(uuidString:))
        } else {
            state.device = nil
        }
        if previous != state.device, let previous, state.active?.device != previous,
           !state.stops.contains(where: { $0.device == previous }) {
            SecItemDelete(query(previous) as CFDictionary)
        }
        if next == nil, previous != state.device || message == nil {
            message = state.device == nil ? nil : "项圈已授权 · 开遛时直连"
        }
    }

    func device(for walk: UUID) -> String? {
        if let active = state.active, active.walk == walk { return active.device }
        if state.lastEnded?.walk == walk { return state.lastEnded?.device }
        return state.stops.first { $0.walk == walk }?.device
    }

    func start(_ walk: UUID, dog: UUID) {
        if state.active == nil && state.stops.isEmpty { message = nil }
        if let old = state.active, old.walk != walk { end(old.walk) }
        if state.active == nil, state.lastEnded?.walk != walk, let device = state.device, state.dog == nil || state.dog == dog,
           !state.stops.contains(where: { $0.walk == walk }) {
            state.active = Request(device: device, walk: walk, stop: false, dog: dog)
        }
        retry()
    }

    func end(_ walk: UUID) {
        if var current = state.active, current.walk == walk {
            current.stop = true
            var updated = state
            updated.active = nil
            updated.lastEnded = current
            updated.stops.append(current)
            state = updated
        }
        retry()
    }

    func recoverOrphan() {
        if let active = state.active { end(active.walk) }
        else if next != nil { retry() }
        else if state.device != nil { message = "项圈已授权 · 开遛时直连" }
    }

    func retryIfNeeded() {
        if needsRetry && timeout == nil { retry() }
    }

    func retry() {
        guard next != nil else { return }
        attempts = 0
        skipped.removeAll()
        resetLink()
        if central == nil { central = CBCentralManager(delegate: self, queue: .main) }
        scan()
    }

    private func resetLink() {
        timeout?.cancel()
        timeout = nil
        sending = nil
        if central?.isScanning == true { central?.stopScan() }
        if let target {
            target.delegate = nil
            self.target = nil
            central?.cancelPeripheralConnection(target)
        }
    }

    private func scan() {
        guard let request = next, needsRetry else { return }
        message = request.stop ? "项圈待确认停止" : "正在连接项圈"
        guard central?.state == .poweredOn else {
            message = request.stop ? "蓝牙不可用 · 项圈待停止" : "蓝牙不可用 · 项圈未确认"
            return
        }
        attempts += 1
        central?.scanForPeripherals(withServices: [Self.service])
        timeout?.cancel()
        timeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(15))
            guard !Task.isCancelled, let self else { return }
            self.failed()
        }
    }

    private func failed() {
        resetLink()
        guard let request = next else { return }
        message = request.stop ? "项圈停止未确认 · 点此重试" : "项圈开遛未确认 · 点此重试"
        guard attempts < 4 else { return }
        timeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            self?.scan()
        }
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        resetLink()
        scan()
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard needsRetry, target == nil, !skipped.contains(peripheral.identifier) else { return }
        central.stopScan()
        target = peripheral
        peripheral.delegate = self
        central.connect(peripheral)
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard peripheral === target else { return }
        peripheral.discoverServices([Self.service])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        if peripheral === target { failed() }
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        if peripheral === target { failed() }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard peripheral === target else { return }
        guard let service = peripheral.services?.first(where: { $0.uuid == Self.service }) else { failed(); return }
        peripheral.discoverCharacteristics([Self.remote, CBUUID(string: WatchCollarLink.profileUUID)], for: service)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard peripheral === target else { return }
        guard let remote = service.characteristics?.first(where: { $0.uuid == Self.remote }) else {
            if error == nil { skipped.insert(peripheral.identifier) }
            failed()
            return
        }
        peripheral.readValue(for: remote)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard peripheral === target, characteristic.uuid == Self.remote, let request = next else { return }
        guard error == nil, let challenge = characteristic.value, let key = key(request.device) else { failed(); return }
        let supportsProfile = characteristic.service?.characteristics?.contains {
            $0.uuid == CBUUID(string: WatchCollarLink.profileUUID)
        } == true && peripheral.maximumWriteValueLength(for: .withResponse) >= 24
        guard let packet = WatchCollarLink.command(key: key, challenge: challenge, walk: request.walk,
            stop: request.stop, dog: supportsProfile ? request.dog : nil) else {
            skipped.insert(peripheral.identifier)
            failed()
            return
        }
        sending = request
        peripheral.writeValue(packet, for: characteristic, type: .withResponse)
    }

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        guard peripheral === target, characteristic.uuid == Self.remote, let sending, sending == next else { return }
        guard error == nil else { failed(); return }
        resetLink()
        if sending.stop {
            state.stops.removeFirst()
            if state.device != sending.device, state.active?.device != sending.device,
               !state.stops.contains(where: { $0.device == sending.device }) {
                SecItemDelete(query(sending.device) as CFDictionary)
            }
            message = "项圈已停止"
            retry()
        } else {
            confirmed = sending.walk
            message = "项圈已确认开遛"
        }
    }
}
