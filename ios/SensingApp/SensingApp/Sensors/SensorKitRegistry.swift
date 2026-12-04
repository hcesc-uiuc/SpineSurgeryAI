//
//  SensorKitRegistry.swift
//  SensingApp
//
//  The single list of every SensorKit sensor the app collects. All wiring
//  (authorization, startRecording, background fetch, debug) iterates this
//  array, so adding a sensor is: write a SensorKitFetcher subclass, add one
//  line here, and add its SRSensorUsage<Name> key to Info.plist.
//

import SensorKit

enum SensorKitRegistry {

    /// Every sensor fetcher, in one place.
    static let all: [SensorKitFetcher] = [
        SensorKitPhoneAccelerometerFetcher.shared,   // #85: replaces CoreMotion
        SensorKitGyroscopeFetcher.shared,
        SensorKitWristDetectionFetcher.shared,
        // Issue #57 - iPhone usage/environment sensors
        SensorKitAmbientPressureFetcher.shared,
        SensorKitPhoneUsageFetcher.shared,
        SensorKitMessagesUsageFetcher.shared,
        SensorKitKeyboardMetricsFetcher.shared,
        // Issue #74
        SensorKitSleepSessionsFetcher.shared,
    ]

    /// Sensors read by the older standalone fetchers (not SensorKitFetcher
    /// subclasses). They still need authorization.
    static let legacySensors: Set<SRSensor> = [
        .accelerometer,
        .photoplethysmogram,
        .ambientLightSensor,
        .deviceUsageReport,
        .wristTemperature,
        .heartRate,
    ]

    /// Sensors whose entitlement value or Info.plist key is not confirmed on a
    /// device yet. Requested in their own call so a failure there cannot block
    /// authorization of everything else.
    static let unconfirmedSensors: Set<SRSensor> = [.sleepSessions]

    /// The main authorization set: every registry and legacy sensor, minus the
    /// unconfirmed ones.
    static var sensors: Set<SRSensor> {
        Set(all.map { $0.sensor }).union(legacySensors).subtracting(unconfirmedSensors)
    }

    /// Requests the main set, then the unconfirmed set. `completion` gets the
    /// main set's error (nil on success); unconfirmed failures are only logged.
    static func requestAuthorization(completion: @escaping (Error?) -> Void) {
        SRSensorReader.requestAuthorization(sensors: sensors) { error in
            SRSensorReader.requestAuthorization(sensors: unconfirmedSensors) { extraError in
                if let extraError {
                    print("SensorKit auth error (unconfirmed sensors): \(extraError)")
                    Logger.shared.append("SensorKit auth error (unconfirmed sensors): \(extraError)")
                }
                completion(error)
            }
        }
    }

    // Sensors added after onboarding, or turned off in Settings, are
    // caught by PermissionAudit (SensorKitSnapshot), which re-shows the SensorKit card.

    /// Every reader: the registry ones plus the legacy standalone ones.
    private static var allReaders: [any SensorKitRecording] {
        all + [SensorKitAccelerometerFetcher.shared, SensorKitPPGFetcher.shared,
               SensorKitAmbientLightFetcher.shared, SensorKitDeviceUsageFetcher.shared,
               SensorKitWristTemperatureFetcher.shared, SensorKitHeartRateFetcher.shared]
    }

    static func startAllRecording(checkAuthorization: Bool) {
        for reader in allReaders {
            if checkAuthorization { reader.startRecordingWithAuthorizationCheck() } else { reader.startRecording() }
        }
    }
}

/// What the registry and the legacy standalone fetchers have in common.
protocol SensorKitRecording {
    func startRecording()
    func startRecordingWithAuthorizationCheck()
}

extension SensorKitFetcher: SensorKitRecording {}
extension SensorKitAccelerometerFetcher: SensorKitRecording {}
extension SensorKitPPGFetcher: SensorKitRecording {}
extension SensorKitAmbientLightFetcher: SensorKitRecording {}
extension SensorKitDeviceUsageFetcher: SensorKitRecording {}
extension SensorKitWristTemperatureFetcher: SensorKitRecording {}
extension SensorKitHeartRateFetcher: SensorKitRecording {}
