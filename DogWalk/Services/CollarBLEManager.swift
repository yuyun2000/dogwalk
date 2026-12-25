import CoreBluetooth
import CoreLocation
import DogWalkCore
import Foundation
import MapKit
import Observation
import OSLog
import SwiftData
import UIKit

@MainActor
@Observable
final class CollarBLEManager: NSObject {
    static let shared = CollarBLEManager()

    static let restoreIdentifier = "com.yunxuanwu.dogwalk.collar.central"
    static let serviceUUID = CBUUID(string: CollarProtocol.serviceUUIDString)
    static let ctrlUUID = CBUUID(string: CollarProtocol.ctrlUUIDString)
    static let statusUUID = CBUUID(string: CollarProtocol.statusUUIDString)
    static let dataStreamUUID = CBUUID(string: CollarProtocol.dataStreamUUIDString)
    static let gpsDiagnosticUUID = CBUUID(string: CollarProtocol.gpsDiagnosticUUIDString)
    static let grantUUID = CBUUID(string: WatchCollarLink.grantUUID)
    static let stepsUUID = CBUUID(string: CollarProtocol.stepsUUIDString)

    enum ConnectionState: Equatable, Sendable {
        case bluetoothUnavailable
        case unauthorized
        case disconnected
        case scanning
        case connecting
        case discovering
        case handshaking
        case ready
        case walking
        case syncing(progress: Double, currentIndex: Int, totalCount: Int)

        var displayText: String {
            switch self {
            case .bluetoothUnavailable: "蓝牙未开启"
            case .unauthorized: "未授权蓝牙权限"
            case .disconnected: "未连接"
            case .scanning: "正在扫描附近项圈…"
            case .connecting: "正在连接项圈…"
            case .discovering: "正在发现项圈服务…"
            case .handshaking: "正在校时并握手…"
            case .ready: "已连接 · 待机"
            case .walking: "已连接 · 实时记录中"
            case .syncing(let progress, let idx, let total):
                "正在同步第 \(idx)/\(max(1, total)) 条轨迹（\(Int((min(1, max(0, progress)) * 100).rounded()))%）"
            }
        }

        var shortBadgeText: String {
            switch self {
            case .bluetoothUnavailable: "蓝牙关闭"
            case .unauthorized: "未授权"
            case .disconnected: "未连接"
            case .scanning: "扫描中"
            case .connecting, .discovering, .handshaking: "连接中"
            case .ready: "已连接"
            case .walking: "记录中"
            case .syncing: "同步中"
            }
        }

        var isConnected: Bool {
            switch self {
            case .discovering, .handshaking, .ready, .walking, .syncing:
                true
            case .bluetoothUnavailable, .unauthorized, .disconnected, .scanning, .connecting:
                false
            }
        }

        var isReadyForCommands: Bool {
            switch self {
            case .ready, .walking, .syncing:
                true
            default:
                false
            }
        }
    }

    struct DiscoveredCollar: Identifiable, Equatable, Sendable {
        let id: UUID
        var name: String
        var rssi: Int
        var advertisedInfo: CollarAdvertisedInfo?
        var lastSeen: Date
    }

    private let logger = Logger(subsystem: "com.yunxuanwu.dogwalk", category: "CollarBLE")
    private let backoffSeconds: [Int] = [2, 4, 8, 15, 30]

    // MARK: - Observable UI State

    private(set) var connectionState: ConnectionState = .disconnected
    private(set) var bluetoothState: CBManagerState = .unknown
    private(set) var discoveredCollars: [DiscoveredCollar] = []
    private(set) var isScanning = false
    private(set) var liveStatus: CollarStatusPacket?
    private(set) var gpsDiagnostic: CollarGPSDiagnostic?
    private(set) var lastDogFix: Date?
    private(set) var liveDogPoints: [RoutePoint] = []
    private(set) var liveDogDistanceMeters: Double = 0
    private(set) var liveDogSteps: Int?
    private(set) var activeCollarSessionID: UInt32?
    private(set) var unsyncedSessions: [CollarSessionSummary] = []
    private(set) var lastSyncDate: Date?
    private(set) var lastStatusMessage: String?
    private(set) var lastErrorMessage: String?
    private(set) var lastSyncedSessionCount: Int = 0

    var isConnected: Bool { connectionState.isConnected }
    var isPaired: Bool { AppSettingsStore.shared.pairedCollarPeripheralID != nil }
    var batteryPct: Int? { gpsDiagnostic == .batteryError ? nil : liveStatus.map { Int($0.batteryPct) } }
    var recordingLabel: String {
        guard connectionState == .walking || connectionState == .ready, let liveStatus else {
            return connectionState.displayText
        }
        return liveStatus.recordingLabel(expected: activeCollarSessionID, diagnostic: gpsDiagnostic)
    }
    var connectedDeviceName: String? {
        connectedPeripheral?.name ?? (AppSettingsStore.shared.pairedCollarName.isEmpty ? nil : AppSettingsStore.shared.pairedCollarName)
    }

    // MARK: - CoreBluetooth Internals

    private var central: CBCentralManager?
    private var modelContext: ModelContext?
    private var discoveredPeripherals: [UUID: CBPeripheral] = [:]
    private var connectedPeripheral: CBPeripheral?
    private var finderCharacteristic: CBCharacteristic?
    private(set) var hasFinder: Bool?
    private(set) var finderNote: String?
    private var finderPending: Bool?
    var canSetFinder: Bool { hasCompletedHandshake && finderCharacteristic != nil && finderPending == nil && hasFinder != nil }
    func setFinder(_ text: String?) {
        guard canSetFinder, let phone = connectedPeripheral, let char = finderCharacteristic,
              phone.identifier.uuidString == AppSettingsStore.shared.pairedCollarPeripheralID,
              let packet = CollarFinder.packet(text) else { return }
        finderPending = text != nil
        finderNote = "等待项圈确认…"
        phone.writeValue(packet, for: char, type: .withResponse)
    }
    private var ctrlCharacteristic: CBCharacteristic?
    private var statusCharacteristic: CBCharacteristic?
    private var dataStreamCharacteristic: CBCharacteristic?

    private var supportsProfile = false
    private var grantCharacteristic: CBCharacteristic?
    private(set) var watchGrant: Data?
    private var manuallyDisconnected = false
    var supportsFind: Bool { hasCompletedHandshake && grantCharacteristic == nil }
    var isWatch4: Bool { grantCharacteristic != nil }
    private var statusNotifyEnabled = false
    private var dataStreamNotifyEnabled = false
    private var hasCompletedHandshake = false

    private var streamAssembler = CollarDataStreamAssembler()
    private var syncQueue: [CollarSessionSummary] = []
    private var activePullSessionID: UInt32?
    private var activePullRetries = 0
    private var totalSessionsInCurrentSync = 0
    private var completedSessionsInCurrentSync = 0
    private var lastIgnoredSyncMessage: String?
    private var manualSyncRequested = false
    private var awaitingAckSessionID: UInt32?

    // Persist intent before STOP. Only the original peripheral may consume it.
    private struct PendingStop: Codable {
        let walkID: UUID
        let discard: Bool
        var wearerID: UUID?
    }
    private var activeWearerID: UUID?
    private var attemptedStart = false
    private var startCheck: Task<Void, Never>?
    private var activeDeviceID: String?
    private var activePhoneWalkID: UUID?
    private var listTimeoutTask: Task<Void, Never>?
    private var needsList = false
    private var pendingStops: [UInt32: PendingStop] {
        get {
            guard let device = AppSettingsStore.shared.pairedCollarPeripheralID,
                  let data = UserDefaults.standard.data(forKey: "collar.stop." + device) else { return [:] }
            return (try? JSONDecoder().decode([UInt32: PendingStop].self, from: data)) ?? [:]
        }
        set {
            guard let device = AppSettingsStore.shared.pairedCollarPeripheralID,
                  let data = try? JSONEncoder().encode(newValue) else { return }
            UserDefaults.standard.set(data, forKey: "collar.stop." + device)
        }
    }

    private var reconnectAttempt = 0
    private var reconnectTask: Task<Void, Never>?
    private var ackFallbackTask: Task<Void, Never>?
    private var pullTimeoutTask: Task<Void, Never>?
    private var stopWalkPullTask: Task<Void, Never>?
    private var scanTimeoutTask: Task<Void, Never>?

    private override init() {
        super.init()
    }

    // MARK: - Lifecycle & Initialization

    func attach(modelContext: ModelContext) {
        if self.modelContext == nil {
            self.modelContext = modelContext
        }
        // Only spin up CBCentralManager automatically at launch if the user has already paired a collar
        // (avoids triggering an unsolicited Bluetooth permission prompt for users without hardware,
        // while preserving seamless background state restoration for paired collars).
        if AppSettingsStore.shared.pairedCollarPeripheralID != nil {
            ensureCentralInitialized()
        }
    }

    func ensureCentralInitialized() {
        guard central == nil else { return }
        let options: [String: Any] = [
            CBCentralManagerOptionRestoreIdentifierKey: Self.restoreIdentifier,
            CBCentralManagerOptionShowPowerAlertKey: true
        ]
        let manager = CBCentralManager(delegate: self, queue: .main, options: options)
        self.central = manager
        updateBluetoothState(manager.state)
    }

    // MARK: - Scanning & Pairing

    func startScan(timeoutSeconds: Int = 20) {
        ensureCentralInitialized()
        guard let central else { return }

        lastErrorMessage = nil
        // The state delegate already reconnects paired devices. Calling it here
        // would recursively scan when the peripheral has fallen out of the cache.
        guard central.state == .poweredOn else {
            if central.state == .unauthorized {
                lastErrorMessage = "请在系统「设置 → 隐私与安全性 → 蓝牙」中允许「带狗去」访问蓝牙。"
            } else if central.state == .poweredOff {
                lastErrorMessage = "请先打开手机蓝牙后再扫描项圈。"
            }
            return
        }

        discoveredCollars.removeAll()
        isScanning = true
        if !connectionState.isConnected {
            connectionState = .scanning
        }
        central.scanForPeripherals(
            withServices: [Self.serviceUUID],
            options: [CBCentralManagerScanOptionAllowDuplicatesKey: true]
        )

        scanTimeoutTask?.cancel()
        scanTimeoutTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(timeoutSeconds))
            guard !Task.isCancelled, let self else { return }
            self.stopScan()
            if self.activeCollarSessionID != nil && !self.isConnected && self.connectionState != .connecting {
                self.scheduleReconnectWithBackoff()
            }
        }
    }

    func stopScan() {
        scanTimeoutTask?.cancel()
        scanTimeoutTask = nil
        guard isScanning else { return }
        central?.stopScan()
        isScanning = false
        if connectionState == .scanning {
            connectionState = .disconnected
        }
    }

    func pair(collar: DiscoveredCollar, bindDogID: UUID? = nil) {
        ensureCentralInitialized()
        stopScan()
        reconnectTask?.cancel()
        reconnectAttempt = 0
        lastErrorMessage = nil

        let settings = AppSettingsStore.shared
        manuallyDisconnected = false
        if connectedPeripheral?.identifier == collar.id, hasCompletedHandshake {
            if let bindDogID { settings.pairedCollarDogID = bindDogID }
            return
        }
        if settings.pairedCollarPeripheralID != collar.id.uuidString {
            guard activeCollarSessionID == nil else {
                lastErrorMessage = "请先结束当前项圈记录再更换设备"
                return
            }
            watchGrant = nil
            clearLiveWalk()
        }
        settings.pairedCollarPeripheralID = collar.id.uuidString
        settings.pairedCollarName = collar.name
        if let bindDogID {
            settings.pairedCollarDogID = bindDogID
        } else if settings.pairedCollarDogID == nil {
            settings.pairedCollarDogID = settings.selectedDogID
        }

        if let existing = connectedPeripheral, existing.identifier != collar.id {
            central?.cancelPeripheralConnection(existing)
            clearPeripheralSessionState()
        }

        WalkSessionManager.shared.syncDogsCatalogToWatch()
        if let peripheral = discoveredPeripherals[collar.id] {
            connect(to: peripheral)
        } else {
            connectToPairedCollarIfNeeded()
        }
    }

    func connectToPairedCollarIfNeeded(explicit: Bool = false) {
        if explicit { manuallyDisconnected = false }
        guard !manuallyDisconnected else { return }
        guard let idString = AppSettingsStore.shared.pairedCollarPeripheralID,
              let uuid = UUID(uuidString: idString) else {
            return
        }
        ensureCentralInitialized()
        guard let central, central.state == .poweredOn else { return }

        if let current = connectedPeripheral, current.identifier == uuid {
            if current.state == .connected || current.state == .connecting {
                return
            }
        }

        let known = central.retrievePeripherals(withIdentifiers: [uuid])
        if let peripheral = known.first {
            discoveredPeripherals[uuid] = peripheral
            connect(to: peripheral)
        } else {
            // Peripheral not in CoreBluetooth cache yet -> scan briefly by SERVICE_UUID and auto-connect on discovery
            startScan(timeoutSeconds: 15)
        }
    }

    func disconnectCollar(keepPairing: Bool = true) {
        guard activeCollarSessionID == nil else {
            lastErrorMessage = "请先结束当前项圈记录再断开"
            return
        }
        manuallyDisconnected = true
        reconnectTask?.cancel()
        reconnectTask = nil
        ackFallbackTask?.cancel()
        pullTimeoutTask?.cancel()
        stopWalkPullTask?.cancel()
        stopScan()

        if let peripheral = connectedPeripheral {
            central?.cancelPeripheralConnection(peripheral)
        }
        clearPeripheralSessionState()
        connectionState = bluetoothState == .poweredOn ? .disconnected : connectionState

        if !keepPairing {
            watchGrant = nil
            AppSettingsStore.shared.clearPairedCollar()
            WalkSessionManager.shared.syncDogsCatalogToWatch()
            unsyncedSessions.removeAll()
            liveStatus = nil
            clearLiveWalk()
            lastStatusMessage = "已解除硬件项圈绑定"
        } else {
            lastStatusMessage = "已断开项圈连接"
        }
    }

    func unpairCollar() {
        disconnectCollar(keepPairing: false)
    }

    // MARK: - Live Walk Integration & User Actions

    func shouldAutoEngageForWalk(dogIDs: [UUID]) -> Bool {
        let settings = AppSettingsStore.shared
        guard settings.collarAutoStartWalkEnabled,
              settings.pairedCollarPeripheralID != nil else {
            return false
        }
        if let boundDog = settings.pairedCollarDogID {
            return dogIDs.contains(boundDog)
        }
        return true
    }

    func startCollarWalk(sessionID: UInt32, walkID: UUID, approxCoordinate: GeoCoordinate?) {
        manuallyDisconnected = false
        activeCollarSessionID = sessionID
        activeDeviceID = AppSettingsStore.shared.pairedCollarPeripheralID
        activePhoneWalkID = walkID
        liveDogSteps = nil
        liveDogPoints = []
        lastDogFix = nil
        liveDogDistanceMeters = 0

        if !isConnected {
            connectToPairedCollarIfNeeded()
        }
        guard hasCompletedHandshake, isConnected, ctrlCharacteristic != nil else {
            logger.notice("Collar not connected on walk start; session \(sessionID) queued for overlap merge on reconnect.")
            return
        }

        let cmd = CollarCtrlCommand.startWalk(
            date: .now,
            sessionId: sessionID,
            approxCoordinate: approxCoordinate
        )
        requestRecording(cmd, sessionID: sessionID)
    }

    private func requestRecording(_ command: CollarCtrlCommand, sessionID: UInt32) {
        startCheck?.cancel()
        attemptedStart = true
        sendCommand(command)
        lastStatusMessage = "正在等待项圈确认开始记录"
        startCheck = Task { [weak self] in
            // A write response only acknowledges delivery, not a started session.
            for attempt in 0..<3 {
                try? await Task.sleep(for: .seconds(3))
                guard !Task.isCancelled, let self, self.hasCompletedHandshake,
                      self.activeCollarSessionID == sessionID,
                      self.activeDeviceID == self.connectedPeripheral?.identifier.uuidString,
                      self.activePhoneWalkID == WalkSessionManager.shared.activeWalkID,
                      WalkSessionManager.shared.isRecording else { return }
                if let status = self.liveStatus, status.mode == .walking || status.mode == .savePending {
                    if status.sessionId != sessionID {
                        self.lastErrorMessage = "项圈仍在处理另一次遛狗，本次记录未确认"
                    }
                    return
                }
                if attempt == 0, let status = self.statusCharacteristic {
                    self.connectedPeripheral?.readValue(for: status)
                } else if attempt == 1, let status = self.liveStatus,
                          status.mode == .idle || status.mode == .charging,
                          self.gpsDiagnostic.map({ [.idle, .probing, .receiving, .finished].contains($0) }) ?? true {
                    self.sendCommand(command)
                } else if attempt == 2 {
                    self.lastStatusMessage = "项圈尚未确认记录，请检查供电和项圈状态。"
                }
            }
        }
    }

    private func clearLiveWalk() {
        liveDogSteps = nil
        startCheck?.cancel()
        startCheck = nil
        activeCollarSessionID = nil
        attemptedStart = false
        activePhoneWalkID = nil
        activeWearerID = nil
        activeDeviceID = nil
        lastDogFix = nil
        liveDogPoints = []
        liveDogDistanceMeters = 0
    }

    // Watch files and BLE transfers can arrive in either order. Retry pending data
    // once its destination exists. A discard arriving after HK ended must still win.
    // Remember the original device before any radio write. A queued WC file or
    // ended event can arrive after process death, in either order.
    func rememberWatchWalk(_ id: UUID, device: String?) {
        guard let device, device == AppSettingsStore.shared.pairedCollarPeripheralID else { return }
        UserDefaults.standard.set(device, forKey: "collar.active." + id.uuidString)
    }

    func finishWatchWalk(_ id: UUID, device: String?, discard: Bool = false) {
        let key = "collar.active." + id.uuidString
        let defaults = UserDefaults.standard
        guard let original = defaults.string(forKey: key) ?? device,
              original == AppSettingsStore.shared.pairedCollarPeripheralID else { return }
        let sid = WatchCollarLink.sessionID(id)
        queueStop(sid, walkID: id, discard: discard)
        defaults.removeObject(forKey: key)
        if !isConnected { connectToPairedCollarIfNeeded() }
    }

    func watchWalkImported(_ id: UUID) {
        if hasCompletedHandshake && pendingStops.values.contains(where: { $0.walkID == id }) {
            requestList()
        }
    }

    func markWatchDiscarded(walkID: UUID) {
        for (sid, stop) in pendingStops where stop.walkID == walkID && !stop.discard {
            queueStop(sid, walkID: walkID, discard: true)
        }
    }

    func stopCollarWalkAndSync(walkID: UUID, discard: Bool = false) {
        guard activePhoneWalkID == walkID else { return }
        endLiveWalk(discard: discard)
    }

    func cancelCollarWalk() {
        endLiveWalk(discard: true)
    }

    private func endLiveWalk(discard: Bool) {
        defer { clearLiveWalk() }
        guard attemptedStart, let sid = activeCollarSessionID, let id = activePhoneWalkID,
              activeDeviceID == AppSettingsStore.shared.pairedCollarPeripheralID else { return }
        queueStop(sid, walkID: id, discard: discard)
    }

    static let awaitingStopMessage = "主人记录已保存，项圈停止待确认。请保持项圈在附近。"
    private var awaitingStopSession: UInt32?
    func trackStopConfirmation(for id: UUID) -> Bool {
        awaitingStopSession = pendingStops.first { $0.value.walkID == id }?.key
        return awaitingStopSession != nil
    }

    func queueStop(_ sid: UInt32, walkID: UUID, discard: Bool) {
        let previous = pendingStops[sid]
        guard previous == nil || previous?.walkID == walkID else { return }
        pendingStops[sid] = PendingStop(walkID: walkID, discard: discard || previous?.discard == true,
                                       wearerID: previous?.wearerID ?? (activePhoneWalkID == walkID ? activeWearerID : nil))
        guard hasCompletedHandshake else { return }
        sendCommand(.stopWalk(sessionId: sid))
        stopWalkPullTask?.cancel()
        stopWalkPullTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(700))
            guard !Task.isCancelled, let self, self.hasCompletedHandshake else { return }
            self.requestList()
        }
    }

    private func requestList(attempt: Int = 0) {
        guard hasCompletedHandshake else { return }
        guard activePullSessionID == nil, awaitingAckSessionID == nil else {
            needsList = true
            return
        }
        needsList = false
        listTimeoutTask?.cancel()
        streamAssembler.reset()
        sendCommand(.reqSessionList)
        listTimeoutTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(8))
            guard !Task.isCancelled, let self, self.hasCompletedHandshake else { return }
            if attempt < 2 {
                self.requestList(attempt: attempt + 1)
            } else {
                self.listTimeoutTask = nil
                self.manualSyncRequested = false
                self.streamAssembler.reset()
                self.lastErrorMessage = "项圈列表查询超时，请重新同步。"
                self.finishSyncCycle(message: "同步未完成")
            }
        }
    }

    func triggerManualSync() {
        lastErrorMessage = nil
        manualSyncRequested = true
        guard hasCompletedHandshake else {
            connectToPairedCollarIfNeeded()
            lastStatusMessage = "项圈未连接，正在尝试重新连接…"
            return
        }
        sendCommand(.syncTime(unixTs: UInt32(max(0, Int64(Date().timeIntervalSince1970)))))
        requestList()
        lastStatusMessage = "正在查询项圈离线轨迹列表…"
    }

    func beepCollar(seconds: UInt8 = 5) {
        guard supportsFind else { return }
        guard isConnected, ctrlCharacteristic != nil else {
            lastErrorMessage = "项圈当前未连接，无法触发蜂鸣寻狗。"
            return
        }
        sendCommand(.beepFind(durationSec: seconds))
        lastStatusMessage = "已向项圈发送 \(min(10, max(1, Int(seconds)))) 秒蜂鸣亮屏寻宠指令"
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
    }

    func updateCollarConfig(walkStrideCm: UInt16 = 38, runStrideCm: UInt16 = 72, autoScreenOffSec: UInt8 = 15) {
        guard isConnected, ctrlCharacteristic != nil else { return }
        guard !isWatch4 else { return }
        sendCommand(.setConfig(
            walkStrideCm: walkStrideCm,
            runStrideCm: runStrideCm,
            autoScreenOffSec: autoScreenOffSec
        ))
    }

    // MARK: - Connection & Handshake Internals

    private func connect(to peripheral: CBPeripheral) {
        guard let central, central.state == .poweredOn else { return }
        connectedPeripheral = peripheral
        peripheral.delegate = self
        connectionState = .connecting
        central.connect(peripheral, options: [
            CBConnectPeripheralOptionNotifyOnDisconnectionKey: true
        ])
    }

    private func clearPeripheralSessionState() {
        liveDogSteps = nil
        startCheck?.cancel()
        startCheck = nil
        connectedPeripheral?.delegate = nil
        connectedPeripheral = nil
        grantReadAttempts = 0
        supportsProfile = false
        finderCharacteristic = nil
        hasFinder = nil
        finderNote = nil
        finderPending = nil
        grantCharacteristic = nil
        ctrlCharacteristic = nil
        statusCharacteristic = nil
        gpsDiagnostic = nil
        dataStreamCharacteristic = nil
        statusNotifyEnabled = false
        dataStreamNotifyEnabled = false
        hasCompletedHandshake = false
        listTimeoutTask?.cancel()
        listTimeoutTask = nil
        needsList = false
        stopWalkPullTask?.cancel()
        liveStatus = nil
        streamAssembler.reset()
        syncQueue.removeAll()
        activePullSessionID = nil
        awaitingAckSessionID = nil
        ackFallbackTask?.cancel()
        pullTimeoutTask?.cancel()
    }

    private func scheduleReconnectWithBackoff() {
        guard AppSettingsStore.shared.pairedCollarPeripheralID != nil,
              bluetoothState == .poweredOn else { return }
        reconnectTask?.cancel()
        let idx = min(reconnectAttempt, backoffSeconds.count - 1)
        let delay = backoffSeconds[idx]
        reconnectAttempt += 1
        logger.info("Scheduling collar reconnect attempt #\(self.reconnectAttempt) in \(delay)s")

        reconnectTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self else { return }
            self.connectToPairedCollarIfNeeded()
        }
    }

    private func updateBluetoothState(_ state: CBManagerState) {
        bluetoothState = state
        switch state {
        case .poweredOn:
            if connectionState == .bluetoothUnavailable || connectionState == .unauthorized {
                connectionState = .disconnected
            }
            if AppSettingsStore.shared.pairedCollarPeripheralID != nil && !isConnected {
                connectToPairedCollarIfNeeded()
            }
        case .unauthorized:
            stopScan()
            clearPeripheralSessionState()
            connectionState = .unauthorized
        case .poweredOff, .unsupported:
            stopScan()
            clearPeripheralSessionState()
            connectionState = .bluetoothUnavailable
        case .resetting:
            clearPeripheralSessionState()
            connectionState = .disconnected
        case .unknown:
            break
        @unknown default:
            connectionState = .bluetoothUnavailable
        }
    }

    private var grantReadAttempts = 0
    private func readWatchGrant() {
        guard hasCompletedHandshake, let grantCharacteristic, grantReadAttempts < 3 else { return }
        grantReadAttempts += 1
        connectedPeripheral?.readValue(for: grantCharacteristic)
    }

    private func completeHandshakeIfReady() {
        guard !hasCompletedHandshake,
              statusNotifyEnabled,
              dataStreamNotifyEnabled,
              ctrlCharacteristic != nil else { return }

        hasCompletedHandshake = true
        reconnectAttempt = 0
        reconnectTask?.cancel()
        streamAssembler.reset()

        let nowUnix = UInt32(max(0, Int64(Date().timeIntervalSince1970)))
        sendCommand(.syncTime(unixTs: nowUnix))

        if grantCharacteristic != nil { readWatchGrant() }
        for sid in pendingStops.keys { sendCommand(.stopWalk(sessionId: sid)) }
        if let activeSID = activeCollarSessionID, WalkSessionManager.shared.isRecording,
           activeDeviceID == connectedPeripheral?.identifier.uuidString,
           activePhoneWalkID == WalkSessionManager.shared.activeWalkID {
            connectionState = liveStatus?.mode == .walking ? .walking : .ready
            // Firmware treats START_WALK with the same active sessionId idempotently, so sending it on
            // mid-walk reconnect resumes seamlessly if the collar rebooted without resetting an active walk.
            if liveStatus?.mode == .walking && liveStatus?.sessionId == activeSID {
                attemptedStart = true
            } else {
                let approx = WalkSessionManager.shared.latestLocation.map {
                    GeoCoordinate(latitude: $0.coordinate.latitude, longitude: $0.coordinate.longitude)
                }
                requestRecording(.startWalk(date: .now, sessionId: activeSID, approxCoordinate: approx), sessionID: activeSID)
            }
        } else if AppSettingsStore.shared.collarAutoSyncEnabled || manualSyncRequested || !pendingStops.isEmpty {
            connectionState = .handshaking
            requestList()
        } else {
            connectionState = .ready
            lastStatusMessage = "项圈已连接并完成校时"
        }
    }

    private func sendCommand(_ command: CollarCtrlCommand) {
        guard let peripheral = connectedPeripheral,
              let ctrl = ctrlCharacteristic else {
            logger.warning("Dropping command \(command.opcode) because CTRL characteristic is unavailable")
            return
        }
        var payload = command.encode()
        if supportsProfile, case .startWalk = command {
            let dogs = WalkSessionManager.shared.activeDogIDs
            if let dog = AppSettingsStore.shared.pairedCollarDogID ?? (dogs.count == 1 ? dogs.first : nil),
               dogs.contains(dog) {
                activeWearerID = dog
                var token = WatchCollarLink.sessionID(dog).littleEndian
                payload = Data([9]) + payload[1..<9]
                withUnsafeBytes(of: &token) { payload.append(contentsOf: $0) }
            }
        }
        let writeType: CBCharacteristicWriteType = ctrl.properties.contains(.write) ? .withResponse : .withoutResponse
        peripheral.writeValue(payload, for: ctrl, type: writeType)
    }

    // MARK: - Incoming STATUS & DATA_STREAM Processing

    private func handleStatusData(_ data: Data) {
        do {
            let packet = try CollarStatusPacket.decode(data)
            let recovered = liveStatus?.mode == .savePending && packet.mode != .savePending
            liveStatus = packet
            if awaitingStopSession != nil, packet.mode == .idle || packet.mode == .charging,
               WalkSessionManager.shared.statusBanner == Self.awaitingStopMessage {
                awaitingStopSession = nil
                WalkSessionManager.shared.statusBanner = "主人记录已保存，项圈已停止采集。"
            }
            if recovered && (!pendingStops.isEmpty || AppSettingsStore.shared.collarAutoSyncEnabled) {
                requestList()
            }

            if packet.mode == .walking {
                if !isActivelySyncing {
                    connectionState = .walking
                }
                guard activeCollarSessionID == packet.sessionId,
                      activeDeviceID == connectedPeripheral?.identifier.uuidString,
                      let walkID = activePhoneWalkID,
                      WalkSessionManager.shared.activeWalkID == walkID,
                      WalkSessionManager.shared.activeCollarSessionID == packet.sessionId else { return }
                if startCheck != nil {
                    startCheck?.cancel()
                    startCheck = nil
                    lastStatusMessage = "项圈已确认本次遛狗记录"
                }
                liveDogDistanceMeters = Double(packet.fusedDistanceMeters)

                if let coord = packet.coordinate {
                    let accuracy = packet.hdop.map { max(3.0, $0 * 5.0) } ?? 12.0
                    let point = RoutePoint(
                        timestampOffsetSeconds: Double(packet.elapsedSec),
                        latitude: coord.latitude,
                        longitude: coord.longitude,
                        horizontalAccuracy: accuracy,
                        altitude: nil
                    )
                    if accuracy <= 18 { lastDogFix = .now }
                    if shouldAppendLiveDogPoint(point) {
                        liveDogPoints.append(point)
                    }
                }
                WalkSessionManager.shared.ingestLiveCollarUpdate(
                    points: liveDogPoints,
                    distanceMeters: liveDogDistanceMeters
                )
            } else if packet.mode == .savePending {
                lastErrorMessage = "项圈轨迹尚未写入，请保持供电，连接校时并同步旧记录以释放空间。"
                if !isActivelySyncing { connectionState = .ready }
            } else if packet.mode == .idle || packet.mode == .charging {
                if connectionState == .walking {
                    connectionState = .ready
                    if activeCollarSessionID != nil { lastStatusMessage = "项圈已停止记录，请检查供电。" }
                }
            }
        } catch {
            logger.error("Failed to decode STATUS packet (\(data.count) B): \(String(describing: error), privacy: .public)")
        }
    }

    private func shouldAppendLiveDogPoint(_ candidate: RoutePoint) -> Bool {
        guard let prev = liveDogPoints.last else { return true }
        let dist = GeoMath.distanceMeters(
            from: GeoCoordinate(latitude: prev.latitude, longitude: prev.longitude),
            to: GeoCoordinate(latitude: candidate.latitude, longitude: candidate.longitude)
        )
        if candidate.timestampOffsetSeconds <= prev.timestampOffsetSeconds && dist < 1.5 {
            return false
        }
        return dist >= 1.5 || (candidate.timestampOffsetSeconds - prev.timestampOffsetSeconds) >= 8.0
    }

    private var isActivelySyncing: Bool {
        if case .syncing = connectionState { return true }
        return false
    }

    private func handleDataStreamNotification(_ data: Data) {
        do {
            let event = try streamAssembler.ingest(data)
            switch event {
            case .progress(let frameType, let sessionId, let received, let total):
                if frameType == .sessionChunk, activePullSessionID == sessionId {
                    let frac = Double(received) / Double(max(1, total))
                    connectionState = .syncing(
                        progress: frac,
                        currentIndex: completedSessionsInCurrentSync + 1,
                        totalCount: max(1, totalSessionsInCurrentSync)
                    )
                    resetPullTimeout(for: sessionId)
                }

            case .sessionList(let summaries):
                guard listTimeoutTask != nil else { return }
                listTimeoutTask?.cancel()
                listTimeoutTask = nil
                var pending = pendingStops
                if summaries.contains(where: { $0.sessionId == self.awaitingStopSession }),
                   WalkSessionManager.shared.statusBanner == Self.awaitingStopMessage,
                   self.liveStatus?.mode != .walking {
                    awaitingStopSession = nil
                    WalkSessionManager.shared.statusBanner = "主人记录已保存，项圈记录已就绪。"
                }
                for item in summaries where item.isSynced { pending[item.sessionId] = nil }
                pendingStops = pending
                let unsynced = summaries.filter { !$0.isSynced && $0.sessionId != activeCollarSessionID }
                unsyncedSessions = unsynced
                let shouldPull = manualSyncRequested || AppSettingsStore.shared.collarAutoSyncEnabled
                manualSyncRequested = false

                // Never import an unclaimed watch recording before its save/discard arrives.
                let wanted = unsynced.filter {
                    pending[$0.sessionId] != nil || (shouldPull && $0.flags & WatchCollarLink.watchFlag == 0)
                }
                if !wanted.isEmpty {
                    syncQueue = wanted
                    totalSessionsInCurrentSync = wanted.count
                    completedSessionsInCurrentSync = 0
                    lastSyncedSessionCount = 0
                    lastIgnoredSyncMessage = nil
                    pullNextQueuedSession()
                } else {
                    finishSyncCycle(message: unsynced.isEmpty ? "项圈已同步，暂无离线轨迹" : "发现 \(unsynced.count) 条未同步离线轨迹")
                }

            case .sessionData(let sessionId, let rawPayload):
                guard activePullSessionID == sessionId else { return }
                pullTimeoutTask?.cancel()
                handleReassembledSessionData(sessionId: sessionId, rawData: rawPayload)

            case .transferResult(let sessionId, let result):
                handleTransferResult(sessionId: sessionId, result: result)
            }
        } catch {
            logger.error("DATA_STREAM frame rejected: \(String(describing: error), privacy: .public)")
            lastErrorMessage = "收到校验失败的数据帧，已丢弃等待重传。"
        }
    }

    private func pullNextQueuedSession() {
        ackFallbackTask?.cancel()
        pullTimeoutTask?.cancel()

        guard !syncQueue.isEmpty else {
            if needsList { requestList(); return }
            let count = lastSyncedSessionCount
            let message: String
            if unsyncedSessions.isEmpty {
                if count == 0, let ignored = lastIgnoredSyncMessage {
                    message = ignored
                } else {
                    message = "已完成同步 \(count) 条项圈轨迹"
                }
            } else {
                message = "仍有轨迹待同步"
            }
            finishSyncCycle(message: message)
            return
        }

        let next = syncQueue.removeFirst()
        activePullSessionID = next.sessionId
        activePullRetries = 0
        streamAssembler.reset(sessionId: next.sessionId)
        connectionState = .syncing(
            progress: 0,
            currentIndex: completedSessionsInCurrentSync + 1,
            totalCount: max(1, totalSessionsInCurrentSync)
        )
        sendCommand(.pullSession(sessionId: next.sessionId, offsetBytes: 0))
        resetPullTimeout(for: next.sessionId)
    }

    private func resetPullTimeout(for sessionId: UInt32) {
        pullTimeoutTask?.cancel()
        pullTimeoutTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(12))
            guard !Task.isCancelled, let self, self.activePullSessionID == sessionId else { return }
            self.retryOrSkipPull(sessionId: sessionId, reason: "传输超时")
        }
    }

    private func retryOrSkipPull(sessionId: UInt32, reason: String) {
        if activePullRetries < 2, isConnected {
            activePullRetries += 1
            logger.warning("Retrying PULL_SESSION \(sessionId) attempt \(self.activePullRetries) due to \(reason, privacy: .public)")
            streamAssembler.reset(sessionId: sessionId)
            sendCommand(.pullSession(sessionId: sessionId, offsetBytes: 0))
            resetPullTimeout(for: sessionId)
        } else {
            lastErrorMessage = "会话 \(sessionId) 同步失败（\(reason)），已跳过。"
            activePullSessionID = nil
            completedSessionsInCurrentSync += 1
            pullNextQueuedSession()
        }
    }

    private func handleReassembledSessionData(sessionId: UInt32, rawData: Data) {
        do {
            let payload = try CollarSessionPayload.decode(rawData)
            guard payload.sessionId == sessionId else {
                retryOrSkipPull(sessionId: sessionId, reason: "会话编号不一致")
                return
            }
            guard sessionId != activeCollarSessionID else {
                activePullSessionID = nil
                pullNextQueuedSession()
                return
            }
            if pendingStops[sessionId]?.discard != true {
                switch persistCollarSession(payload) {
                case .failed:
                    retryOrSkipPull(sessionId: sessionId, reason: "本机写入失败，项圈保留原记录")
                    return
                case .saved: lastSyncedSessionCount += 1
                case .alreadyPersisted: break
                case .ignored(let reason):
                    lastIgnoredSyncMessage = reason
                }
            }
            activePullSessionID = nil
            awaitingAckSessionID = sessionId
            completedSessionsInCurrentSync += 1

            sendCommand(.ackSession(sessionId: sessionId))

            // Fallback timer in case firmware doesn't emit a 0x21 ACK_OK frame
            ackFallbackTask?.cancel()
            ackFallbackTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled, let self, self.awaitingAckSessionID == sessionId else { return }
                self.awaitingAckSessionID = nil
                self.lastErrorMessage = "项圈未确认同步，将在下次连接时重试。"
                self.pullNextQueuedSession()
            }
        } catch {
            logger.error("DWCK decode/CRC32 failed for session \(sessionId): \(String(describing: error), privacy: .public)")
            retryOrSkipPull(sessionId: sessionId, reason: "CRC32 校验未通过")
        }
    }

    private func handleTransferResult(sessionId: UInt32, result: CollarTransferResult) {
        switch result.statusCode {
        case .ackOK:
            // Watch4 also repeats ACK_OK for a retried STOP on an already synced SID.
            if isWatch4 && awaitingAckSessionID != sessionId {
                pendingStops[sessionId] = nil
                unsyncedSessions.removeAll { $0.sessionId == sessionId }
            }
            if awaitingAckSessionID == sessionId {
                awaitingAckSessionID = nil
                pendingStops[sessionId] = nil
                unsyncedSessions.removeAll { $0.sessionId == sessionId }
                ackFallbackTask?.cancel()
                pullNextQueuedSession()
            }
        case .eofOK:
            // If all 0x20 chunks arrived, `handleReassembledSessionData` already cleared `activePullSessionID`.
            // If `activePullSessionID == sessionId` when EOF arrives, at least one chunk was lost -> retry immediately.
            if activePullSessionID == sessionId {
                pullTimeoutTask?.cancel()
                retryOrSkipPull(sessionId: sessionId, reason: "传输分片缺失")
            }
        case .notFound, .invalidOffset, .readError:
            if activePullSessionID == sessionId {
                pullTimeoutTask?.cancel()
                activePullSessionID = nil
                lastErrorMessage = "项圈返回错误：\(result.statusCode.displayName)"
                completedSessionsInCurrentSync += 1
                pullNextQueuedSession()
            }
        }
    }

    private func finishSyncCycle(message: String) {
        ackFallbackTask?.cancel()
        pullTimeoutTask?.cancel()
        activePullSessionID = nil
        awaitingAckSessionID = nil
        totalSessionsInCurrentSync = 0
        completedSessionsInCurrentSync = 0
        if unsyncedSessions.isEmpty && lastErrorMessage == nil { lastSyncDate = .now }
        lastStatusMessage = message
        if isConnected {
            connectionState = liveStatus?.mode == .walking ? .walking : .ready
        }
    }

    // MARK: - SwiftData Fusion & Persistence

    enum PersistenceResult { case saved, alreadyPersisted, ignored(String), failed }

    func persistCollarSession(_ payload: CollarSessionPayload) -> PersistenceResult {
        let base = modelContext ?? DogWalkModelContainer.shared.mainContext
        // A failed save must not be visible as a successful duplicate on the next pull.
        let context = ModelContext(base.container)
        context.autosaveEnabled = false
        do {
            return try storeSession(payload, in: context)
        } catch {
            return .failed
        }
    }

    private func storeSession(_ payload: CollarSessionPayload, in context: ModelContext) throws -> PersistenceResult {
        let deviceName = connectedDeviceName ?? "DogWalk-Collar"
        var metrics = payload.toActivityMetrics(collarDeviceName: deviceName)
        func route(_ target: WalkEntity?) -> [RoutePoint] {
            let leash = UserDefaults.standard.double(forKey: "collar.leashMeters")
            metrics.leashMeters = (1...15).contains(leash) ? leash : 0
            if let wearer = pendingStops[payload.sessionId]?.wearerID, target?.dogIDs.contains(wearer) == true {
                metrics.wearerID = wearer
            } else if let ids = target?.dogIDs, ids.count == 1 { metrics.wearerID = ids.first }
            metrics.collarOffsetSeconds = payload.startDate.timeIntervalSince(target?.startDate ?? payload.startDate)
            let result = payload.correctedRoute(owner: target?.routePoints ?? [],
                ownerStart: target?.startDate ?? payload.startDate,
                leash: leash)
            if result.adjusted > 0 { metrics.leashCorrections = result.adjusted }
            // Keep the second-by-second sequence for stops, turnarounds and later watch merges.
            return result.points
        }
        let fusedDist = Double(payload.fusedDistanceMeters)

        let existingWalks = try context.fetch(FetchDescriptor<WalkEntity>())

        // 1. Direct upgrade when this collar session was explicitly launched alongside a phone walk
        if let targetWalkID = pendingStops[payload.sessionId]?.walkID {
            if let saved = existingWalks.first(where: { $0.collarSessionIDValue == payload.sessionId }) {
                // A preserved standalone UUID can differ after an upgrade. Never ACK a conflicting ID.
                if saved.id == targetWalkID || (saved.source == .watch &&
                    WatchCollarLink.sessionID(targetWalkID) == payload.sessionId &&
                    saved.startDate <= payload.endDate && saved.endDate >= payload.startDate) {
                    return .alreadyPersisted
                }
                return .failed
            }
            guard let targetWalk = existingWalks.first(where: { $0.id == targetWalkID }) else { return .failed }
            if targetWalk.collarSessionIDValue == payload.sessionId { return .alreadyPersisted }
            guard targetWalk.collarSessionIDValue == nil else { return .failed }
            if CollarRoute.isLeftBehind(payload: payload, owner: targetWalk.routePoints,
                                        ownerStart: targetWalk.startDate, ownerDistance: targetWalk.distanceMeters) {
                if targetWalk.hasDogRoute || targetWalk.dogDistanceMeters != nil || targetWalk.dogActivity != nil {
                    targetWalk.clearCollarData()
                    guard PersistenceHelper.save(context, source: "CollarBLEManager.ignoreLeftBehindLive") else {
                        return .failed
                    }
                    WalkSessionManager.shared.afterDataChanged(context: context)
                }
                let notice = "检测到项圈本次未带出门（留在原地静止），已忽略该项圈数据并保留主人散步。"
                WalkSessionManager.shared.statusBanner = notice
                return .ignored(notice)
            }
            let dogPoints = route(targetWalk)
            targetWalk.updateDogRoute(dogPoints)
            targetWalk.dogDistanceMeters = fusedDist
            targetWalk.dogActivity = metrics
            targetWalk.collarSessionIDValue = payload.sessionId
            targetWalk.updatedAt = .now
            let ok = PersistenceHelper.save(context, source: "CollarBLEManager.upgradeLiveWalk")
            if ok {
                WalkSessionManager.shared.statusBanner = dogPoints.isEmpty
                    ? (metrics.includesStepDistance == true ? "已同步狗狗运动数据，按步估距 \(ChineseFormat.distance(fusedDist))" : isWatch4 ? "已同步狗狗运动数据，无有效定位距离" : "已同步狗狗运动数据，估算距离 \(ChineseFormat.distance(fusedDist))")
                    : "已用项圈完整轨迹补全狗狗双轨数据（\(ChineseFormat.distance(fusedDist))）"
                WalkSessionManager.shared.afterDataChanged(context: context)
            }
            return ok ? .saved : .failed
        }

        // 2. Match against existing walks via CollarWalkMatcher
        let candidates = existingWalks.map { walk in
            CollarWalkCandidate(
                id: walk.id,
                startDate: walk.startDate,
                endDate: walk.endDate,
                dogIDs: walk.dogIDs,
                collarSessionID: walk.collarSessionIDValue
            )
        }
        let boundDogID = AppSettingsStore.shared.pairedCollarDogID ?? AppSettingsStore.shared.selectedDogID
        let decision = CollarWalkMatcher.match(
            session: payload,
            candidates: candidates,
            boundDogID: boundDogID
        )

        switch decision {
        case .alreadySynced:
            logger.info("Collar session \(payload.sessionId) already persisted; skipping duplicate insert.")
            return .alreadyPersisted

        case .attachToExisting(let walkID):
            guard let targetWalk = existingWalks.first(where: { $0.id == walkID }) else { return .failed }
            if CollarRoute.isLeftBehind(payload: payload, owner: targetWalk.routePoints,
                                        ownerStart: targetWalk.startDate, ownerDistance: targetWalk.distanceMeters) {
                if targetWalk.hasDogRoute || targetWalk.dogDistanceMeters != nil || targetWalk.dogActivity != nil {
                    targetWalk.clearCollarData()
                    guard PersistenceHelper.save(context, source: "CollarBLEManager.ignoreLeftBehindAttach") else {
                        return .failed
                    }
                    WalkSessionManager.shared.afterDataChanged(context: context)
                }
                let notice = "检测到项圈本次未带出门（留在原地静止），已忽略该项圈数据并保留主人散步。"
                WalkSessionManager.shared.statusBanner = notice
                return .ignored(notice)
            }
            let dogPoints = route(targetWalk)
            targetWalk.updateDogRoute(dogPoints)
            targetWalk.dogDistanceMeters = fusedDist
            targetWalk.dogActivity = metrics
            targetWalk.collarSessionIDValue = payload.sessionId
            targetWalk.updatedAt = .now
            let ok = PersistenceHelper.save(context, source: "CollarBLEManager.attachToExisting")
            if ok {
                WalkSessionManager.shared.statusBanner = "已将项圈离线轨迹自动归并至同一次散步（狗跑 \(ChineseFormat.distance(fusedDist))）"
                WalkSessionManager.shared.afterDataChanged(context: context)
            }
            return ok ? .saved : .failed

        case .createStandaloneWalk:
            if CollarRoute.isStationaryStandalone(payload: payload) {
                let notice = "检测到项圈在原地静止空录，已忽略并清理该缓存会话。"
                WalkSessionManager.shared.statusBanner = notice
                return .ignored(notice)
            }
            let dogPoints = route(nil)
            let walkers = try context.fetch(FetchDescriptor<WalkerEntity>())
            let defaultWalker = walkers.first(where: \.isMe) ?? walkers.first
            let dogs = try context.fetch(FetchDescriptor<DogEntity>())
            let resolvedDogID = boundDogID ?? dogs.first?.id
            let walkID = UUID()

            let entity = WalkEntity(
                id: walkID,
                startDate: payload.startDate,
                endDate: payload.endDate,
                activeSeconds: max(1, Int(payload.durationSec)),
                distanceMeters: fusedDist,
                averageHeartRate: nil,
                source: .collar,
                walkerID: defaultWalker?.id,
                walkerName: defaultWalker?.name ?? "项圈独立记录",
                hkWorkoutID: nil,
                dogIDs: resolvedDogID.map { [$0] } ?? [],
                placeName: nil,
                cityName: nil,
                note: "由 \(deviceName) 离线记录并自动同步",
                points: [],
                dogPoints: dogPoints,
                dogDistanceMeters: fusedDist,
                dogActivity: metrics,
                collarSessionID: payload.sessionId,
                updatedAt: .now
            )
            context.insert(entity)
            let ok = PersistenceHelper.save(context, source: "CollarBLEManager.createStandaloneWalk")
            if ok {
                WalkSessionManager.shared.statusBanner = "已同步 1 条项圈离线遛狗记录（\(ChineseFormat.distance(fusedDist))）"
                WalkSessionManager.shared.afterDataChanged(context: context)
                if !dogPoints.isEmpty {
                    let container = context.container
                    Task {
                        let (place, city) = await WalkSessionManager.walkPlace(dogPoints, speedLimit: 18)
                        guard place != nil || city != nil else { return }
                        let bg = ModelContext(container)
                        bg.autosaveEnabled = false
                        if let walks = try? bg.fetch(FetchDescriptor<WalkEntity>()),
                           let latest = walks.first(where: { $0.id == walkID }),
                           latest.placeName == nil, latest.placeEdited != true {
                            latest.placeName = place
                            latest.cityName = latest.cityName ?? city
                            latest.updatedAt = .now
                            if PersistenceHelper.save(bg) {
                                WalkSessionManager.shared.afterDataChanged(context: context)
                            }
                        }
                    }
                }
            }
            return ok ? .saved : .failed
        }
    }

    // MARK: - DEBUG Dual-Track Preview Simulator

    #if DEBUG
    /// Generates a realistic Shenzhen Bay Park dual-track walk (pure WGS-84 stored, round-tripped through binary DWCK)
    /// so developers can immediately preview dual-track MapKit rendering and dog activity breakdown on Simulator/device.
    @discardableResult
    func injectSimulatedDualTrackWalk(in context: ModelContext, dogID: UUID?) -> WalkEntity? {
        let dogs = (try? context.fetch(FetchDescriptor<DogEntity>())) ?? []
        let targetDogID = dogID ?? AppSettingsStore.shared.pairedCollarDogID ?? AppSettingsStore.shared.selectedDogID ?? dogs.first?.id
        let walkers = (try? context.fetch(FetchDescriptor<WalkerEntity>())) ?? []
        let defaultWalker = walkers.first(where: \.isMe) ?? walkers.first

        let durationSec: UInt32 = 1320 // 22 min
        let startDate = Date().addingTimeInterval(-TimeInterval(durationSec) - 300)
        let startTs = UInt32(max(0, Int64(startDate.timeIntervalSince1970)))

        // Pure WGS-84 coordinates along Shenzhen Bay Park coastal boardwalk (displayed via GCJ-02 transform in MapKit)
        let baseLat = 22.51360
        let baseLon = 113.94520
        let stepCount = 44 // 1 point every 30s

        var ownerPoints: [RoutePoint] = []
        var collarTrackPoints: [CollarTrackPoint] = []

        for i in 0...stepCount {
            let t = Double(i) / Double(stepCount)
            let angle = t * .pi * 1.15
            // Owner walks a gentle coastal curve (~1.38 km)
            let ownerLat = baseLat + 0.0046 * sin(angle) + 0.0012 * t
            let ownerLon = baseLon + 0.0085 * t + 0.0011 * cos(angle)
            ownerPoints.append(RoutePoint(
                timestampOffsetSeconds: Double(i * 30),
                latitude: ownerLat,
                longitude: ownerLon,
                horizontalAccuracy: 5.5,
                altitude: 6.0
            ))

            // Dog weaves excitedly around the owner with 2x distance and sprint bursts
            let subSteps = 3
            for s in 0..<subSteps {
                if i == stepCount && s > 0 { break }
                let dt = UInt16(i * 30 + s * 10)
                let progress = (Double(i) + Double(s) / Double(subSteps)) / Double(stepCount)
                let wave = sin(progress * .pi * 14.0)
                let dash = cos(progress * .pi * 9.0)
                let pAngle = progress * .pi * 1.15
                let pOwnerLat = baseLat + 0.0046 * sin(pAngle) + 0.0012 * progress
                let pOwnerLon = baseLon + 0.0085 * progress + 0.0011 * cos(pAngle)

                let dogLat = pOwnerLat + 0.00048 * wave + 0.00018 * dash
                let dogLon = pOwnerLon + 0.00055 * dash
                let isSprint = (i % 7 == 2 && s == 1)
                let activity: CollarActivityState = isSprint ? .sprint : (s == 0 ? .sniffWalk : .trot)
                let speedCmps: UInt16 = isSprint ? 610 : (activity == .trot ? 280 : 125)
                let flags: UInt8 = isSprint ? 0x05 : 0x01

                collarTrackPoints.append(CollarTrackPoint(
                    dtSec: dt,
                    latE7: Int32((dogLat * 10_000_000.0).rounded()),
                    lonE7: Int32((dogLon * 10_000_000.0).rounded()),
                    speedCmps: speedCmps,
                    hdopX10: 11,
                    activityState: activity,
                    stepDelta: isSprint ? 36 : 14,
                    flags: flags
                ))
            }
        }

        // Round-trip through binary DWCK format so the preview validates the real wire codec!
        let rawPayload = CollarSessionPayload(
            sessionId: startTs,
            startUnixTs: startTs,
            durationSec: durationSec,
            fusedDistanceMeters: 2860,
            restSec: 120,
            walkSec: 540,
            trotSec: 450,
            sprintSec: 210,
            sprintCount: 6,
            maxSpeedCmps: 620,
            points: collarTrackPoints
        )
        let encoded = rawPayload.encode()
        guard let decoded = try? CollarSessionPayload.decode(encoded) else {
            return nil
        }

        let ownerDistance = max(1380, GeoMath.totalDistanceMeters(points: ownerPoints))
        let entity = WalkEntity(
            startDate: startDate,
            endDate: startDate.addingTimeInterval(TimeInterval(durationSec)),
            activeSeconds: Int(durationSec),
            distanceMeters: ownerDistance,
            source: .phone,
            walkerID: defaultWalker?.id,
            walkerName: defaultWalker?.name ?? "我",
            dogIDs: targetDogID.map { [$0] } ?? [],
            placeName: "深圳湾公园（双轨模拟）",
            cityName: "深圳市",
            note: "StickS3 项圈模拟双轨记录：可切换「双轨对比 / 仅看主人 / 仅看狗狗」查看运动统计。",
            points: ownerPoints,
            dogPoints: decoded.toRoutePoints(),
            dogDistanceMeters: Double(decoded.fusedDistanceMeters),
            dogActivity: decoded.toActivityMetrics(collarDeviceName: "DogWalk-Collar-DEMO"),
            collarSessionID: decoded.sessionId,
            updatedAt: .now
        )
        context.insert(entity)
        guard PersistenceHelper.save(context, source: "CollarBLEManager.injectSimulatedDualTrackWalk") else {
            return nil
        }
        WalkSessionManager.shared.afterDataChanged(context: context)
        lastStatusMessage = "已生成 1 条双轨模拟散步记录"
        return entity
    }
    #endif
}

/// CoreBluetooth is initialized with `queue: .main`, so every delegate callback is already delivered
/// synchronously on the main dispatch queue. This box bridges non-Sendable Objective-C CB types
/// into `MainActor.assumeIsolated` without strict-concurrency warnings.
private struct MainQueueCBBox<Value>: @unchecked Sendable {
    let value: Value
}

// MARK: - CBCentralManagerDelegate

extension CollarBLEManager: CBCentralManagerDelegate {
    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        let state = central.state
        MainActor.assumeIsolated {
            self.updateBluetoothState(state)
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, willRestoreState dict: [String: Any]) {
        let restoredBox = MainQueueCBBox(value: (dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral]) ?? [])
        MainActor.assumeIsolated {
            guard !self.manuallyDisconnected, let targetID = AppSettingsStore.shared.pairedCollarPeripheralID else {
                return
            }
            if let matching = restoredBox.value.first(where: { $0.identifier.uuidString == targetID }) {
                self.discoveredPeripherals[matching.identifier] = matching
                self.connectedPeripheral = matching
                matching.delegate = self
                if matching.state == .connected {
                    self.connectionState = .discovering
                    matching.discoverServices([Self.serviceUUID])
                } else if matching.state == .connecting {
                    self.connectionState = .connecting
                }
            }
        }
    }

    nonisolated func centralManager(
        _ central: CBCentralManager,
        didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        let rssiInt = RSSI.intValue
        let localName = (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? peripheral.name
        let mfgData = advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data
        let peripheralBox = MainQueueCBBox(value: peripheral)

        MainActor.assumeIsolated {
            let discovered = peripheralBox.value
            let resolvedName = localName ?? "DogWalk-Collar"
            let advInfo = mfgData.flatMap { CollarAdvertisedInfo.parse(manufacturerData: $0) }
            let id = discovered.identifier
            self.discoveredPeripherals[id] = discovered

            let item = DiscoveredCollar(
                id: id,
                name: resolvedName,
                rssi: rssiInt,
                advertisedInfo: advInfo,
                lastSeen: .now
            )
            if let existingIdx = self.discoveredCollars.firstIndex(where: { $0.id == id }) {
                self.discoveredCollars[existingIdx] = item
            } else {
                self.discoveredCollars.append(item)
                self.discoveredCollars.sort { $0.rssi > $1.rssi }
            }

            // If scanning to rediscover our already-paired collar, auto-connect right away
            if let pairedID = AppSettingsStore.shared.pairedCollarPeripheralID,
               pairedID == id.uuidString, !self.manuallyDisconnected,
               !self.isConnected,
               self.connectionState != .connecting {
                self.stopScan()
                self.connect(to: discovered)
            }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        let peripheralBox = MainQueueCBBox(value: peripheral)
        MainActor.assumeIsolated {
            let connected = peripheralBox.value
            guard self.connectedPeripheral === connected, !self.manuallyDisconnected,
                  connected.identifier.uuidString == AppSettingsStore.shared.pairedCollarPeripheralID else {
                self.central?.cancelPeripheralConnection(connected)
                return
            }
            self.logger.info("Connected to collar \(connected.name ?? connected.identifier.uuidString, privacy: .public)")
            self.connectedPeripheral = connected
            connected.delegate = self
            self.statusNotifyEnabled = false
            self.dataStreamNotifyEnabled = false
            self.hasCompletedHandshake = false
            self.connectionState = .discovering
            if let name = connected.name, !name.isEmpty {
                AppSettingsStore.shared.pairedCollarName = name
            }
            connected.discoverServices([Self.serviceUUID])
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        let errText = error?.localizedDescription
        let failedID = peripheral.identifier
        MainActor.assumeIsolated {
            guard self.connectedPeripheral?.identifier == failedID else { return }
            self.logger.error("Failed to connect to collar: \(errText ?? "unknown", privacy: .public)")
            self.clearPeripheralSessionState()
            self.connectionState = .disconnected
            if let errText {
                self.lastErrorMessage = "连接项圈失败：\(errText)"
            }
            self.scheduleReconnectWithBackoff()
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        let errText = error?.localizedDescription
        let peripheralID = peripheral.identifier.uuidString
        MainActor.assumeIsolated {
            guard self.connectedPeripheral?.identifier.uuidString == peripheralID else { return }
            self.logger.notice("Collar disconnected: \(errText ?? "clean", privacy: .public)")
            let wasPaired = AppSettingsStore.shared.pairedCollarPeripheralID == peripheralID
            self.clearPeripheralSessionState()
            self.connectionState = self.bluetoothState == .poweredOn ? .disconnected : self.connectionState
            if wasPaired {
                if self.activeCollarSessionID != nil {
                    self.lastStatusMessage = "蓝牙已断开，正在尝试重连并核对项圈记录。"
                }
                self.scheduleReconnectWithBackoff()
            }
        }
    }
}

// MARK: - CBPeripheralDelegate

extension CollarBLEManager: CBPeripheralDelegate {
    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        let errText = error?.localizedDescription
        let peripheralBox = MainQueueCBBox(value: peripheral)
        MainActor.assumeIsolated {
            guard self.connectedPeripheral === peripheralBox.value else { return }
            if let errText {
                self.lastErrorMessage = "发现项圈服务失败：\(errText)"
                return
            }
            let p = peripheralBox.value
            guard let service = p.services?.first(where: { $0.uuid == Self.serviceUUID }) else {
                self.lastErrorMessage = "未在设备上找到 DogWalk 项圈 GATT 服务。"
                return
            }
            p.discoverCharacteristics([Self.ctrlUUID, Self.statusUUID, Self.dataStreamUUID, Self.gpsDiagnosticUUID, Self.stepsUUID, Self.grantUUID, CBUUID(string: WatchCollarLink.profileUUID), CBUUID(string: CollarFinder.uuid)], for: service)
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        let errText = error?.localizedDescription
        let peripheralBox = MainQueueCBBox(value: peripheral)
        let serviceBox = MainQueueCBBox(value: service)
        MainActor.assumeIsolated {
            guard self.connectedPeripheral === peripheralBox.value else { return }
            if let errText {
                self.lastErrorMessage = "发现项圈特征值失败：\(errText)"
                return
            }
            guard let characteristics = serviceBox.value.characteristics else { return }
            self.supportsProfile = characteristics.contains { $0.uuid.uuidString == WatchCollarLink.profileUUID }
            for char in characteristics {
                switch char.uuid {
                case CBUUID(string: CollarFinder.uuid):
                    self.finderCharacteristic = char
                case Self.grantUUID:
                    self.grantCharacteristic = char
                case Self.ctrlUUID:
                    self.ctrlCharacteristic = char
                case Self.statusUUID:
                    self.statusCharacteristic = char
                case Self.gpsDiagnosticUUID, Self.stepsUUID:
                    peripheralBox.value.setNotifyValue(true, for: char)
                    peripheralBox.value.readValue(for: char)
                case Self.dataStreamUUID:
                    self.dataStreamCharacteristic = char
                default:
                    break
                }
            }

            guard let statusChar = self.statusCharacteristic,
                  let dataChar = self.dataStreamCharacteristic,
                  self.ctrlCharacteristic != nil else {
                self.lastErrorMessage = "项圈缺少必需的协议特征值（CTRL / STATUS / DATA_STREAM）。"
                return
            }

            let p = peripheralBox.value
            self.connectionState = .handshaking
            p.setNotifyValue(true, for: statusChar)
            p.setNotifyValue(true, for: dataChar)
            p.readValue(for: statusChar)
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        let errText = error?.localizedDescription
        let uuidString = characteristic.uuid.uuidString
        let notifying = characteristic.isNotifying
        let id = peripheral.identifier
        MainActor.assumeIsolated {
            guard self.connectedPeripheral?.identifier == id else { return }
            // Optional diagnostics and live steps must not affect the walk handshake.
            guard uuidString.caseInsensitiveCompare(CollarProtocol.statusUUIDString) == .orderedSame ||
                  uuidString.caseInsensitiveCompare(CollarProtocol.dataStreamUUIDString) == .orderedSame else { return }
            if let errText {
                self.lastErrorMessage = "订阅通知失败：\(errText)"
                return
            }
            if uuidString.caseInsensitiveCompare(CollarProtocol.statusUUIDString) == .orderedSame && notifying {
                self.statusNotifyEnabled = true
            } else if uuidString.caseInsensitiveCompare(CollarProtocol.dataStreamUUIDString) == .orderedSame && notifying {
                self.dataStreamNotifyEnabled = true
            }
            self.completeHandshakeIfReady()
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        let uuidString = characteristic.uuid.uuidString
        let peripheralID = peripheral.identifier
        let value = error == nil ? characteristic.value : nil
        MainActor.assumeIsolated {
            guard self.connectedPeripheral?.identifier == peripheralID else { return }
            if uuidString == CollarFinder.uuid {
                if let value, value.count == 1, let flag = value.first, flag <= 1 {
                    self.hasFinder = flag == 1
                } else {
                    self.finderNote = "无法读取寻主牌状态，请重连项圈。"
                }
                return
            }
            guard let value else {
                if uuidString == WatchCollarLink.grantUUID {
                    if self.grantReadAttempts >= 3 {
                        self.lastErrorMessage = "未取得 Apple Watch 直连授权，请核对配对后重新连接项圈"
                    } else {
                        Task { @MainActor [weak self] in
                            try? await Task.sleep(for: .seconds(2))
                            guard self?.connectedPeripheral?.identifier == peripheralID else { return }
                            self?.readWatchGrant()
                        }
                    }
                }
                return
            }
            if uuidString == WatchCollarLink.grantUUID, value.count == 32, self.hasCompletedHandshake {
                self.watchGrant = value
                if let finder = self.finderCharacteristic {
                    self.connectedPeripheral?.readValue(for: finder)
                }
                WalkSessionManager.shared.syncDogsCatalogToWatch()
            } else if uuidString.caseInsensitiveCompare(CollarProtocol.statusUUIDString) == .orderedSame {
                self.handleStatusData(value)
            } else if uuidString.caseInsensitiveCompare(CollarProtocol.stepsUUIDString) == .orderedSame,
                      let sid = self.activeCollarSessionID,
                      let steps = CollarProtocol.steps(value, for: sid) {
                self.liveDogSteps = steps
            } else if uuidString.caseInsensitiveCompare(CollarProtocol.gpsDiagnosticUUIDString) == .orderedSame,
                      value.count == 1, let code = value.first {
                self.gpsDiagnostic = CollarGPSDiagnostic(rawValue: code)
            } else if uuidString.caseInsensitiveCompare(CollarProtocol.dataStreamUUIDString) == .orderedSame {
                self.handleDataStreamNotification(value)
            }
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        if characteristic.uuid.uuidString == CollarFinder.uuid {
            let box = MainQueueCBBox(value: characteristic)
            let ok = error == nil
            MainActor.assumeIsolated {
                guard self.finderCharacteristic === box.value, let enabled = self.finderPending else { return }
                self.finderPending = nil
                if ok {
                    self.hasFinder = enabled
                    self.finderNote = enabled ? "项圈已保存，唤醒项圈 App 即可查看。" : "已从项圈移除号码。"
                } else {
                    self.finderNote = "写入失败，请重连后核对。"
                }
            }
            return
        }
        guard let errText = error?.localizedDescription else { return }
        let id = peripheral.identifier
        MainActor.assumeIsolated {
            guard self.connectedPeripheral?.identifier == id else { return }
            self.logger.error("CTRL write failed: \(errText, privacy: .public)")
            self.lastErrorMessage = "向项圈写入指令失败：\(errText)"
        }
    }
}
