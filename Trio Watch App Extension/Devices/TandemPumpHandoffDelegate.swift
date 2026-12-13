import Foundation
import LoopKit

/// The Tandem hand-off prototype's host: it saves the kit's state and stores nothing else. The watch sends the
/// pump no insulin command, and the iPhone reads what the pump did from the pump's own history once it has it back.
final class TandemPumpHandoffDelegate: PumpManagerDelegate {
    /// Called on the kit's delegate queue after its state is saved.
    var onChange: (() -> Void)?
    private let stateURL: URL

    init(stateURL: URL) {
        self.stateURL = stateURL
    }

    func pumpManagerDidUpdateState(_ pumpManager: PumpManager) {
        do {
            let data = try PropertyListSerialization.data(fromPropertyList: pumpManager.rawState, format: .binary, options: 0)
            try data.write(to: stateURL, options: .atomic)
        } catch {
            WatchLogger.shared.error(.pump, "Saving the Tandem pump state failed", error: error)
        }
        onChange?()
    }

    func pumpManager(
        _: PumpManager,
        hasNewPumpEvents _: [NewPumpEvent],
        lastReconciliation _: Date?,
        replacePendingEvents _: Bool,
        completion: @escaping (Error?) -> Void
    ) {
        completion(nil)
    }

    func deviceManagerControlDidBecomeReady(_: DeviceManager) {
        WatchLogger.shared.info(.pump, "Tandem pump answered: this watch holds it")
        onChange?()
    }

    func pumpManager(_: PumpManager, didError error: PumpManagerError) {
        WatchLogger.shared.warning(.pump, "Tandem pump reported an error", error: error)
    }

    func pumpManager(_: PumpManager, didUpdate _: PumpManagerStatus, oldStatus _: PumpManagerStatus) {
        onChange?()
    }

    func pumpManagerBLEHeartbeatDidFire(_: PumpManager) {}
    func pumpManagerMustProvideBLEHeartbeat(_: PumpManager) -> Bool { false }
    func pumpManagerWantsDeletion(_: PumpManager) async {}
    func pumpManagerPumpWasReplaced(_: PumpManager) {}
    func pumpManager(_: PumpManager, didUpdatePumpRecordsBasalProfileStartEvents _: Bool) {}

    func pumpManager(
        _: PumpManager,
        didReadReservoirValue units: Double,
        at date: Date,
        completion: @escaping (Result<
            (newValue: ReservoirValue, lastValue: ReservoirValue?, areStoredValuesContinuous: Bool),
            Error
        >)
            -> Void
    ) {
        completion(.success((
            newValue: HandoffReservoirValue(startDate: date, unitVolume: units),
            lastValue: nil,
            areStoredValuesContinuous: true
        )))
    }

    func pumpManager(_: PumpManager, didAdjustPumpClockBy _: TimeInterval) {}

    func pumpManager(
        _: PumpManager,
        didRequestBasalRateScheduleChange _: BasalRateSchedule,
        completion: @escaping (Error?) -> Void
    ) {
        // schedules are the phone's; the watch never changes them
        completion(TandemPumpHandoffError.readOnly)
    }

    func startDateToFilterNewPumpEvents(for _: PumpManager) -> Date { Date().addingTimeInterval(-24 * 60 * 60) }

    var detectedSystemTimeOffset: TimeInterval { 0 }
    /// The watch doses nothing from this screen.
    var automaticDosingEnabled: Bool { false }
    var automatedTreatmentState: AutomatedTreatmentState? { nil }

    func deviceManager(
        _: DeviceManager,
        logEventForDeviceIdentifier _: String?,
        type: DeviceLogEntryType,
        message: String,
        completion: ((Error?) -> Void)?
    ) {
        WatchLogger.shared.debug(.pump, "Tandem pump \(type): \(message)")
        completion?(nil)
    }

    @MainActor func issueAlert(_ alert: Alert) async {
        WatchLogger.shared.warning(.pump, "Tandem pump alert: \(alert.identifier.alertIdentifier)")
    }

    @MainActor func retractAlert(identifier _: Alert.Identifier) async {}

    func doesIssuedAlertExist(identifier _: Alert.Identifier) async throws -> Bool { false }
    func lookupAllUnretracted(managerIdentifier _: String) async throws -> [PersistedAlert] { [] }
    func lookupAllUnacknowledgedUnretracted(managerIdentifier _: String) async throws -> [PersistedAlert] { [] }
    func recordRetractedAlert(_: Alert, at _: Date) async throws {}
}

enum TandemPumpHandoffError: Error {
    case readOnly
}

private struct HandoffReservoirValue: ReservoirValue {
    let startDate: Date
    let unitVolume: Double
}
