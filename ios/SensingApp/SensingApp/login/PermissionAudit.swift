//
//  PermissionAudit.swift
//  SensingApp
//
//  File checks to see if permissions are still given / approved by user
//  The card filter (PermissionsFlowView), the launch audit (AuthLoginView) and the foreground
//  audit (MainAppView) all use it, so any permission turned off re-shows its card.
//

import UIKit
import CoreMotion
import CoreLocation
import HealthKit
import UserNotifications
import SensorKit

enum PermissionAudit {

    static let notificationsFlagKey = "journey_notifications_authorized"
    static let sensorKitFlagKey = "sk_authorization_status"

    static func isGranted(_ permission: JourneyPermission) -> Bool {
        switch permission {
        case .motion:
            // No motion hardware (simulator) counts as granted.
            return !CMMotionActivityManager.isActivityAvailable()
                || CMMotionActivityManager.authorizationStatus() == .authorized
        case .location:
            return CLLocationManager().authorizationStatus == .authorizedAlways
        case .sensorKit:
            // Every required sensor, not just one (sleep sessions excluded, see registry).
            return SensorKitSnapshot.current().allOn
        case .notifications:
            // Synchronous proxy, kept fresh by syncNotificationsFlag().
            return UserDefaults.standard.bool(forKey: notificationsFlagKey)
        case .backgroundRefresh:
            return backgroundRefreshOK(status: UIApplication.shared.backgroundRefreshStatus,
                                       lowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled)
        case .health:
            // iOS hides read denials, so this can only tell "never asked".
            // Every type must have been asked, so an added type re-shows the card.
            guard HKHealthStore.isHealthDataAvailable() else { return false }
            let store = HKHealthStore()
            return healthReadTypes.allSatisfy { store.authorizationStatus(for: $0) != .notDetermined }
        }
    }

    /// Background tasks (sensor fetch, uploads) only run with Background App Refresh.
    /// Low Power Mode turns it off system-wide and the patient can't switch it back
    /// on until that ends, so it doesn't block; nor does restricted (parental
    /// controls / device management), which the patient can't change.
    static func backgroundRefreshOK(status: UIBackgroundRefreshStatus, lowPowerMode: Bool) -> Bool {
        switch status {
        case .available:  return true
        case .restricted:
            log("PermissionAudit: Background App Refresh is restricted on this device")
            return true
        case .denied:     return lowPowerMode
        @unknown default: return true
        }
    }

    /// Everything the Health card asks for: the Home/Sensors tiles plus every type
    /// HealthKitManager records. Its own request runs from background tasks, where
    /// iOS can't show the sheet, so anything missing here is never collected.
    static var healthReadTypes: Set<HKObjectType> {
        let tiles: [HKObjectType] = [
            HKQuantityType(.stepCount), HKQuantityType(.heartRate),
            HKQuantityType(.distanceWalkingRunning), HKQuantityType(.activeEnergyBurned),
            HKQuantityType(.flightsClimbed), HKQuantityType(.heartRateVariabilitySDNN),
            HKQuantityType(.oxygenSaturation), HKCategoryType(.sleepAnalysis),
        ]
        return Set(tiles).union(SupportedMetric.allCases.compactMap { $0.hkType })
    }

    /// SensorKit comes from one snapshot so each audit reads the sensors once.
    private static func allGranted(_ sensorKit: SensorKitSnapshot) -> Bool {
        sensorKit.allOn && JourneyPermission.allCases.allSatisfy { $0 == .sensorKit || isGranted($0) }
    }

    /// Shared by both audits. The sync pass reports first; the async pass
    /// refreshes the notifications flag and checks again.
    static func audit(onMissing: @escaping () -> Void) {
        let sensorKit = SensorKitSnapshot.current()
        if !sensorKit.allOn { log(sensorKit.summary) }
        #if !targetEnvironment(simulator)
        // All sensors on but the flag says otherwise (old "denied" left behind)
        if sensorKit.allOn,
           UserDefaults.standard.integer(forKey: sensorKitFlagKey) != SRAuthorizationStatus.authorized.rawValue {
            sensorKitDidBecomeGranted()
        }
        #endif
        if !allGranted(sensorKit) { onMissing() }
        Task {
            await syncNotificationsFlag()
            if !allGranted(sensorKit) { onMissing() }
        }
    }

    /// sk_authorization_status after a SensorKit request; nil = leave it alone.
    /// An unexpected error (e.g. a sensor missing from the entitlement) says nothing
    /// about sensors already allowed, and "denied" would stop Mash's six readers.
    static func sensorKitFlag(afterRequestError error: Error?) -> SRAuthorizationStatus? {
        guard let error else { return .authorized }
        let ns = error as NSError
        // 8201 = nothing left to ask; not a failure.
        return ns.domain == "SRErrorDomain" && ns.code == 8201 ? .authorized : nil
    }

    static func log(_ line: String) {
        print(line)
        Logger.shared.append(line)
    }

    static func syncNotificationsFlag() async {
        let status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        UserDefaults.standard.set(status == .authorized || status == .provisional,
                                  forKey: notificationsFlagKey)
    }

    /// Call when the SensorKit card is passed. Mash's standalone readers gate on
    /// sk_authorization_status, and a re-enabled sensor needs recording restarted.
    static func sensorKitDidBecomeGranted() {
        UserDefaults.standard.set(SRAuthorizationStatus.authorized.rawValue, forKey: sensorKitFlagKey)
        SensorKitRegistry.startAllRecording(checkAuthorization: true)
    }
}

// MARK: - SensorKit snapshot

/// One read of every required sensor's status. Each SRSensorReader is a round
/// trip to the SensorKit daemon, so a decision takes one snapshot.
struct SensorKitSnapshot {
    let statuses: [SRSensor: SRAuthorizationStatus]

    /// Not authorized (turned off or never asked).
    var off: [SRSensor] {
        statuses.filter { $0.value != .authorized }.map(\.key).sorted { $0.rawValue < $1.rawValue }
    }
    var allOn: Bool { off.isEmpty }
    /// Some sensor was never asked about, so the system sheet can still show.
    var hasUndecided: Bool { statuses.values.contains(.notDetermined) }
    /// What the card lists: only once the sheet has nothing left to ask.
    var turnedOff: [SRSensor] { hasUndecided ? [] : off }

    var summary: String {
        let parts = off.map { "\($0.consentName)=\(statuses[$0] == .notDetermined ? "undecided" : "off")" }
        return "PermissionAudit: SensorKit not on: \(parts.joined(separator: ", "))"
    }

    static func current() -> SensorKitSnapshot {
        #if targetEnvironment(simulator)
        let read: (SRSensor) -> SRAuthorizationStatus = { _ in .authorized }   // no SensorKit here
        #else
        let read: (SRSensor) -> SRAuthorizationStatus = { SRSensorReader(sensor: $0).authorizationStatus }
        #endif
        return SensorKitSnapshot(statuses: Dictionary(uniqueKeysWithValues: SensorKitRegistry.sensors.map { ($0, read($0)) }))
    }
}

// MARK: - Participant-facing sensor names (SensorKit card)

extension SRSensor {
    var consentName: String {
        switch self {
        case .accelerometer:        return "Wrist movement"
        case .rotationRate:         return "Rotation"
        case .onWristState:         return "Watch wear time"
        case .ambientPressure:      return "Elevation"
        case .ambientLightSensor:   return "Ambient light"
        case .deviceUsageReport:    return "Phone usage"
        case .phoneUsageReport:     return "Phone calls"
        case .messagesUsageReport:  return "Messages"
        case .keyboardMetrics:      return "Keyboard"
        case .photoplethysmogram:   return "Pulse sensor"
        case .heartRate:            return "Heart rate"
        case .wristTemperature:     return "Wrist temperature"
        case .sleepSessions:        return "Sleep"
        default:                    return rawValue
        }
    }

    var consentDetail: String {
        switch self {
        case .accelerometer:        return "How your wrist moves, from Apple Watch"
        case .rotationRate:         return "How your device turns as you move"
        case .onWristState:         return "When your Apple Watch is being worn"
        case .ambientPressure:      return "Changes in elevation, like taking stairs"
        case .ambientLightSensor:   return "How bright your surroundings are"
        case .deviceUsageReport:    return "How often you use your phone but never what you do in apps"
        case .phoneUsageReport:     return "Number and length of calls but never who or what is said"
        case .messagesUsageReport:  return "Number of messages but never their content or contacts"
        case .keyboardMetrics:      return "Typing speed and accuracy but never what you type"
        case .photoplethysmogram:   return "Light-based pulse readings from Apple Watch"
        case .heartRate:            return "Heart rate from Apple Watch"
        case .wristTemperature:     return "Skin temperature from Apple Watch during sleep"
        case .sleepSessions:        return "When you sleep and for how long"
        default:                    return ""
        }
    }
}
