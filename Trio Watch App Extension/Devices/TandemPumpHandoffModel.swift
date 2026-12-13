import Combine
import Foundation
import LoopKit
import TandemKit
import WatchConnectivity

/// Prototype of a Tandem pump moving from the iPhone to this watch. A Mobi pairs with one device at a time, so the
/// watch takes the pump only by pairing with the pump's PIN, after the iPhone has handed it off. The watch then
/// holds the pump's link and reads it; it sends the pump no insulin command.
@MainActor final class TandemPumpHandoffModel: ObservableObject {
    static let shared = TandemPumpHandoffModel()

    enum Phase: Equatable {
        case idle
        case asking
        case needsCode
        case pairing
        case holding
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var message: String?
    @Published private(set) var isConnected = false
    @Published private(set) var reservoirUnits: Double?
    @Published private(set) var batteryPercent: Int?
    @Published private(set) var lastSync: Date?
    @Published private(set) var isReading = false

    private var pump: TandemPumpManager?
    private let delegate: TandemPumpHandoffDelegate
    private let stateURL: URL
    private let localStateURL: URL

    private init() {
        let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        stateURL = directory.appendingPathComponent("tandem-handoff-pump.plist")
        localStateURL = directory.appendingPathComponent("tandem-handoff-local.plist")
        delegate = TandemPumpHandoffDelegate(stateURL: stateURL)
        delegate.onChange = { [weak self] in
            Task { @MainActor in self?.refresh() }
        }
        if let raw = Self.plist(at: stateURL), let manager = TandemPumpManager(rawState: raw) {
            install(manager)
            refresh()
        }
    }

    private static func plist(at url: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return (try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)) as? [String: Any]
    }

    private func install(_ manager: TandemPumpManager) {
        manager.delegateQueue = DispatchQueue(label: "org.nightscout.Trio.watch.tandemHandoff")
        manager.pumpManagerDelegate = delegate
        pump = manager
    }

    func takeFromPhone() {
        guard pump == nil, phase == .idle else { return }
        let session = WCSession.default
        guard session.activationState == .activated, session.isReachable else {
            message = String(localized: "Can't reach your iPhone. Open Trio on it and try again.")
            return
        }
        phase = .asking
        message = nil
        session.sendMessage([WatchMessageKeys.tandemHandoffQuery: true], replyHandler: { reply in
            let export = reply[WatchMessageKeys.tandemHandoffExport] as? Data
            let refusal = reply[WatchMessageKeys.tandemHandoffRefusal] as? String
            Task { @MainActor in self.adopt(export: export, refusal: refusal) }
        }, errorHandler: { error in
            let text = error.localizedDescription
            Task { @MainActor in
                self.phase = .idle
                self.message = text
            }
        })
    }

    private func adopt(export: Data?, refusal: String?) {
        guard let export,
              let raw = (try? PropertyListSerialization.propertyList(from: export, options: [], format: nil)) as? [String: Any],
              let configuration = SharedDeviceConfiguration(rawValue: raw),
              let manager = TandemPumpManager(adopting: configuration, localState: Self.plist(at: localStateURL))
        else {
            phase = .idle
            message = refusal == WatchMessageKeys.tandemHandoffNotHandedOff
                ? String(localized: "Hand off the pump on your iPhone first: in Trio, open the pump's settings and choose Hand off pump.")
                : String(localized: "Your iPhone has no Tandem pump to hand off.")
            return
        }
        WatchLogger.shared.info(.pump, "Tandem pump adopted from the iPhone's export; it needs pairing")
        install(manager)
        delegate.pumpManagerDidUpdateState(manager)
        phase = .needsCode
    }

    func pair(code: String) {
        guard let pump, phase == .needsCode else { return }
        phase = .pairing
        message = nil
        pump.pairToTakeControl(code: code, searchingFor: 60) { error in
            let text = error.map { error -> String in
                if case PumpCommError.pumpNotConnected = error {
                    return String(
                        localized: "No pump ready to pair was found. Place the pump on its charging pad, pick it up, double-press its button, then try again."
                    )
                }
                return (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
            Task { @MainActor in
                WatchLogger.shared.info(.pump, text.map { "Pairing the Tandem pump failed: \($0)" } ?? "Tandem pump paired")
                self.phase = .needsCode
                self.message = text
                self.refresh()
            }
        }
    }

    /// `ensureCurrentPumpData` answers from the last read for minutes after it, so a tap would do nothing.
    func readPump() {
        guard let pump, !isReading else { return }
        isReading = true
        pump.attemptReconnect { _ in
            Task { @MainActor in
                self.isReading = false
                self.refresh()
            }
        }
    }

    /// The pump keeps delivering as it was set; the iPhone takes it back by pairing again.
    func giveBack() {
        guard let pump else { return }
        if let local = pump.localState,
           let data = try? PropertyListSerialization.data(fromPropertyList: local, format: .binary, options: 0)
        {
            try? data.write(to: localStateURL, options: .atomic)
        }
        pump.releaseControl()
        WatchLogger.shared.info(.pump, "Tandem pump given back")
        retire()
        message = String(localized: "Pump given back. On your iPhone, open Hand off pump and choose Take Back Pump.")
    }

    /// Forgets a pump this watch adopted but has not paired with.
    func cancel() {
        guard phase == .needsCode else { return }
        retire()
        message = nil
    }

    private func retire() {
        pump?.pumpManagerDelegate = nil
        pump = nil
        try? FileManager.default.removeItem(at: stateURL)
        phase = .idle
        isReading = false
        isConnected = false
        reservoirUnits = nil
        batteryPercent = nil
        lastSync = nil
    }

    private func refresh() {
        guard let pump else { return }
        isConnected = pump.state.isConnected
        reservoirUnits = pump.reservoirLevel?.unitVolume
        batteryPercent = pump.status.pumpBatteryChargeRemaining.map { Int(($0 * 100).rounded()) }
        lastSync = pump.lastSync
        guard phase != .asking, phase != .pairing else { return }
        switch pump.state.controlHandoff {
        case .holding,
             .taking:
            phase = .holding
        case .needsPairing:
            if phase == .holding {
                message = String(localized: "The pump is paired with another device now. Pair again to use it from this watch.")
            }
            phase = .needsCode
        case .released:
            retire()
        }
    }
}
