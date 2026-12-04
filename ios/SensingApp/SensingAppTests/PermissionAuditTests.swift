//
//  PermissionAuditTests.swift
//  SensingAppTests
//
//  Issue #83: PermissionAudit and the SensorKit sensor set it checks.
//

import Foundation
import XCTest
import SensorKit
import HealthKit
@testable import SensingApp

@MainActor
final class PermissionAuditTests: XCTestCase {

    // Info.plist NSSensorKitUsageDetail key and entitlement value per sensor.
    // A new sensor needs a row here, an Info.plist key and an entitlement value.
    private let config: [SRSensor: (usageKey: String, entitlement: String)] = [
        .accelerometer:       ("SRSensorUsageMotion",            "motion-accelerometer"),
        .rotationRate:        ("SRSensorUsageMotion",            "motion-rotation-rate"),
        .onWristState:        ("SRSensorUsageWristDetection",    "on-wrist"),
        .ambientPressure:     ("SRSensorUsageElevation",         "ambient-pressure"),
        .ambientLightSensor:  ("SRSensorUsageAmbientLightSensor","ambient-light-sensor"),
        .deviceUsageReport:   ("SRSensorUsageDeviceUsage",       "device-usage"),
        .phoneUsageReport:    ("SRSensorUsagePhoneUsage",        "phone-usage"),
        .messagesUsageReport: ("SRSensorUsageMessageUsage",      "messages-usage"),
        .keyboardMetrics:     ("SRSensorUsageKeyboardMetrics",   "keyboard-metrics"),
        .photoplethysmogram:  ("SRSensorUsagePPG",               "PPG"),
        .heartRate:           ("SRSensorUsageHeartRate",         "heart-rate"),
        .wristTemperature:    ("SRSensorUsageWristTemperature",  "wrist-temperature"),
        .sleepSessions:       ("SRSensorUsageSleep",             "Sleep-session"),
    ]

    private var allRequested: Set<SRSensor> {
        SensorKitRegistry.sensors.union(SensorKitRegistry.unconfirmedSensors)
    }

    // MARK: - Sensor set

    func testSleepSessionsNeverBlock() {
        XCTAssertFalse(SensorKitRegistry.sensors.contains(.sleepSessions))
        XCTAssertTrue(SensorKitRegistry.unconfirmedSensors.contains(.sleepSessions))
    }

    func testRequiredSetIsRegistryPlusLegacy() {
        let registry = Set(SensorKitRegistry.all.map { $0.sensor })
        XCTAssertTrue(SensorKitRegistry.sensors.isSuperset(of: SensorKitRegistry.legacySensors))
        XCTAssertTrue(SensorKitRegistry.sensors.isSuperset(of: registry.subtracting(SensorKitRegistry.unconfirmedSensors)))
        XCTAssertTrue(SensorKitRegistry.sensors.contains(.accelerometer), "dropped once by 84bcbbc; new installs never granted it")
    }

    // MARK: - Config the card depends on (a missing piece blocks every participant)

    func testEverySensorHasConsentCopy() {
        for sensor in allRequested {
            XCTAssertNotEqual(sensor.consentName, sensor.rawValue, "\(sensor.rawValue) has no participant-facing name")
            XCTAssertFalse(sensor.consentDetail.isEmpty, "\(sensor.rawValue) has no participant-facing detail")
        }
    }

    func testEverySensorHasAKnownConfigRow() {
        for sensor in allRequested {
            XCTAssertNotNil(config[sensor], "\(sensor.rawValue): add it to this test's config table")
        }
    }

    func testEverySensorHasAnInfoPlistUsageKey() throws {
        let detail = try XCTUnwrap(Bundle.main.object(forInfoDictionaryKey: "NSSensorKitUsageDetail") as? [String: Any])
        for sensor in allRequested {
            guard let key = config[sensor]?.usageKey else { continue }
            let entry = detail[key] as? [String: Any]
            XCTAssertNotNil(entry, "Info.plist is missing \(key) for \(sensor.rawValue)")
            if SensorKitRegistry.sensors.contains(sensor) {
                XCTAssertEqual(entry?["Required"] as? Bool, true, "\(key) should be Required: the card blocks on it")
            }
        }
    }

    func testEverySensorHasAnEntitlement() throws {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("SensingApp/SensingApp.entitlements")
        let plist = try XCTUnwrap(NSDictionary(contentsOf: url))
        let allowed = Set(try XCTUnwrap(plist["com.apple.developer.sensorkit.reader.allow"] as? [String]))
        for sensor in allRequested {
            guard let value = config[sensor]?.entitlement else { continue }
            XCTAssertTrue(allowed.contains(value), "entitlements are missing \(value) for \(sensor.rawValue)")
        }
    }

    // MARK: - isGranted

    func testSimulatorTreatsHardwareOnlyPermissionsAsGranted() throws {
        #if targetEnvironment(simulator)
        XCTAssertTrue(PermissionAudit.isGranted(.motion))
        XCTAssertTrue(PermissionAudit.isGranted(.sensorKit))
        XCTAssertTrue(SensorKitSnapshot.current().allOn)
        #else
        throw XCTSkip("simulator only")
        #endif
    }

    func testNotificationsCheckFollowsTheFlag() {
        let key = PermissionAudit.notificationsFlagKey
        let saved = UserDefaults.standard.object(forKey: key)
        defer { UserDefaults.standard.set(saved, forKey: key) }

        UserDefaults.standard.set(true, forKey: key)
        XCTAssertTrue(PermissionAudit.isGranted(.notifications))
        UserDefaults.standard.set(false, forKey: key)
        XCTAssertFalse(PermissionAudit.isGranted(.notifications))
    }

    /// HealthKitManager asks for its own types only from background tasks, where
    /// iOS can't show the sheet, so the card must cover every one of them.
    func testHealthCardCoversEveryRecordedType() {
        let card = Set(PermissionAudit.healthReadTypes.map(\.identifier))
        for metric in SupportedMetric.allCases {
            guard let type = metric.hkType else { continue }
            XCTAssertTrue(card.contains(type.identifier), "Health card never asks for \(metric.rawValue)")
        }
        XCTAssertTrue(card.contains(HKQuantityType(.stepCount).identifier))
        XCTAssertTrue(card.contains(HKCategoryType(.sleepAnalysis).identifier))
    }

    // MARK: - Background App Refresh

    func testBackgroundRefreshRules() {
        XCTAssertTrue(PermissionAudit.backgroundRefreshOK(status: .available, lowPowerMode: false))
        XCTAssertFalse(PermissionAudit.backgroundRefreshOK(status: .denied, lowPowerMode: false), "turned off → card")
        XCTAssertTrue(PermissionAudit.backgroundRefreshOK(status: .denied, lowPowerMode: true), "Low Power Mode can't be fixed by the patient")
        XCTAssertTrue(PermissionAudit.backgroundRefreshOK(status: .restricted, lowPowerMode: false))
    }

    func testBackgroundRefreshCardIsSettingsOnlyAndBeforeHealth() {
        XCTAssertTrue(JourneyPermission.backgroundRefresh.settingsOnly)
        XCTAssertEqual(JourneyPermission.allCases.last, .health, "Health stays last (biggest sheet)")
    }

    // MARK: - SensorKit request flag (#3)

    func testSensorKitFlagAfterRequest() {
        XCTAssertEqual(PermissionAudit.sensorKitFlag(afterRequestError: nil), .authorized)
        let nothingToAsk = NSError(domain: "SRErrorDomain", code: 8201)
        XCTAssertEqual(PermissionAudit.sensorKitFlag(afterRequestError: nothingToAsk), .authorized)
        // Any other error must NOT write "denied": that stops Mash's six standalone readers.
        let entitlement = NSError(domain: "SRErrorDomain", code: 0)
        XCTAssertNil(PermissionAudit.sensorKitFlag(afterRequestError: entitlement))
        XCTAssertNil(PermissionAudit.sensorKitFlag(afterRequestError: NSError(domain: "Other", code: 8201)))
    }

    // MARK: - SensorKit snapshot (#4)

    func testSnapshotAllOn() {
        let s = SensorKitSnapshot(statuses: [.heartRate: .authorized, .keyboardMetrics: .authorized])
        XCTAssertTrue(s.allOn)
        XCTAssertTrue(s.off.isEmpty)
        XCTAssertTrue(s.turnedOff.isEmpty)
    }

    func testSnapshotUndecidedMeansAskWithTheSheet() {
        // A newly added sensor: the card shows the system sheet, not the list.
        let s = SensorKitSnapshot(statuses: [.heartRate: .authorized, .keyboardMetrics: .notDetermined,
                                             .messagesUsageReport: .denied])
        XCTAssertFalse(s.allOn)
        XCTAssertTrue(s.hasUndecided)
        XCTAssertEqual(Set(s.off), [.keyboardMetrics, .messagesUsageReport])
        XCTAssertTrue(s.turnedOff.isEmpty, "list mode only once nothing is left to ask")
    }

    func testSnapshotTurnedOffListsExactlyTheDenied() {
        let s = SensorKitSnapshot(statuses: [.heartRate: .authorized, .keyboardMetrics: .denied,
                                             .messagesUsageReport: .denied])
        XCTAssertFalse(s.hasUndecided)
        XCTAssertEqual(Set(s.turnedOff), [.keyboardMetrics, .messagesUsageReport])
        XCTAssertTrue(s.summary.contains("Keyboard=off"), s.summary)
    }

    func testCurrentSnapshotCoversEveryRequiredSensor() {
        XCTAssertEqual(Set(SensorKitSnapshot.current().statuses.keys), SensorKitRegistry.sensors)
    }

    // MARK: - audit

    /// Invariant: the sync pass reports first, and the async pass still runs.
    func testAuditReportsMissingInBothPasses() async throws {
        let key = PermissionAudit.notificationsFlagKey
        let saved = UserDefaults.standard.object(forKey: key)
        defer { UserDefaults.standard.set(saved, forKey: key) }

        // Location is never Always in a fresh test host, so something stays missing.
        try XCTSkipIf(PermissionAudit.isGranted(.location), "test host has Always location")
        UserDefaults.standard.set(false, forKey: key)

        var calls = 0
        let bothPasses = expectation(description: "sync + async pass")
        bothPasses.expectedFulfillmentCount = 2
        PermissionAudit.audit {
            calls += 1
            bothPasses.fulfill()
        }
        XCTAssertEqual(calls, 1, "sync pass must report before MainAppView draws")
        await fulfillment(of: [bothPasses], timeout: 5)
    }
}
