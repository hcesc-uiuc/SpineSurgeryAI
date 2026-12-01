//
//  DebugTabView.swift
//  SensingApp
//
//  Debug tab (DEBUG-only). Extracted from MainAppView.swift (was the DebugView property + its helpers).
//

import SwiftUI
import CoreMotion
import CoreLocation
import HealthKit

struct DebugTabView: View {

    var onLogout: () -> Void

    @State private var showDeniedAlert   = false
    @State private var showSettingsAlert = false
    @State private var showImportData    = false
    @State private var showSensorKitStatus = false
    @State private var healthCheckResult: String?
    @State private var participantIDInput: String = ""
    @AppStorage("journey_participant_id_temp") private var savedParticipantID: String = ParticipantID.current
    @State private var showSavedToast = false
    @StateObject var HKManager = HealthKitManager()
    @Environment(\.scenePhase) var scenePhase
    let motionActivityManager = CMMotionActivityManager()

    var body: some View {
        ScrollView {
            VStack {
                Text("Journey app")
                    .font(.title2)
                    .padding(5)

                HStack {
                    TextField("Participant ID", text: $participantIDInput)
                        .textFieldStyle(.roundedBorder)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .onAppear {
                            if savedParticipantID != "unidentified" {
                                participantIDInput = savedParticipantID
                            }else{
                                participantIDInput = "Add a userid"
                            }
                        }
                    Button("Save") {
                        savedParticipantID = participantIDInput
                        UserDefaults.standard.set(participantIDInput, forKey: "journey_participant_id_temp")
                        
                        // UIApplication​.shared​.send​Action(resign​First​Responder…) dismisses the keyboard immediately on Save
                        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
                        
                        //a capsule-shaped Text("​Participant ​ID saved") using .thin​Material appears below the text field, fades in with with​Animation, then auto-dismisses after 2 seconds
                        withAnimation { showSavedToast = true }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                            withAnimation { showSavedToast = false }
                        }
                    }
                    .buttonStyle(.borderedProminent)
                }
                .padding(.horizontal)
                .padding(.bottom, 4)

                if showSavedToast {
                    Text("Participant ID saved")
                        .font(.subheadline)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                        .background(.thinMaterial, in: Capsule())
                        .transition(.opacity)
                }

                // Load sensor values from a CSV instead of editing them in code.
                Button("Imported Data…") {
                    showImportData = true
                }
                .padding(.top, 10)
                .sheet(isPresented: $showImportData) {
                    ImportDataView()
                }
                
                Button("Delete last 15 days of files") {
                    /* Example: clean the app's to-be-processed folder */
                    let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                        .appendingPathComponent("processed")
                    let preview = Uploader.shared.deleteFilesCreatedInLast(days: 15, in: dir, dryRun: true)
                    let removed = Uploader.shared.deleteFilesCreatedInLast(days: 15, in: dir)
                    let names = removed.map { $0.lastPathComponent }.joined(separator: "\n  ")
                    
                    print("Deleted \(removed.count) files from \(dir.lastPathComponent):\n  \(names)")
                    Logger.shared.append("Deleted \(removed.count) files from \(dir.lastPathComponent):\n  \(names)")
                }
                .padding(.top, 10)
                

                Button("SensorKit status…") {
                    showSensorKitStatus = true
                }
                .sheet(isPresented: $showSensorKitStatus) {
                    SensorKitStatusView()
                }

                Button("Ask for sensorkit permissions") {
                    let sk = SensorKitManager()
                    sk.askForAuthorization()
                }
                .padding(.top, 10)

                //            Button("Fetch Recorded Data") {
                //                Task { await fetchRecordedData() }
                //            }
                //            .padding(.top, 10)
                
                //            Button("Start Survey") {
                //                isSurveyPresented = true
                //            }
                //            .disabled(appState.isCompletedToday)
                //            .sheet(isPresented: $isSurveyPresented) {
                //                SurgerySurveyView(appState: appState, authManager: authManager)
                //            }
                
                //            Button("Fetch data") {
                //                Task { await self.fetchRecordedData() }
                //            }.padding(.top, 30)
                
                Button("Store Sensorkit Data") {
                    Task {
                        print("SensorKit fetcher is called")
                        SensorKitRegistry.all.forEach { $0.fetchLatestData() }
                        SensorKitAccelerometerFetcher.shared.fetchLatestData()
                        //SensorKitGyroscopeFetcher.shared.fetchLatestData()
                        //SensorKitWristDetectionFetcher.shared.fetchLatestData()
                        SensorKitPPGFetcher.shared.fetchLatestData()
                        SensorKitAmbientLightFetcher.shared.fetchLatestData()
                        SensorKitDeviceUsageFetcher.shared.fetchLatestData()
                        SensorKitWristTemperatureFetcher.shared.fetchLatestData()
                        SensorKitHeartRateFetcher.shared.fetchLatestData()
                    }
                }.padding(.top, 10)
                
                Button("Insert 1hr Accel to sqlite/csv") {
                    AcclerometerRecorder.shared.simulateAccelerometerDataStroage()
                }.padding(.top, 10)
                
                Button("Insert into SQLite db") {
                    Task {
                        //Task will happen asynchronously
                        let N = 50
                        for i in 0..<N {
                            
                            let unixTime = Date().timeIntervalSince1970 * 1000
                            
                            // random size of 2-4 with random content
                            let size  = Int.random(in: 2...4)
                            let bytes = (0..<size).map { _ in UInt8.random(in: 0...255) }
                            
                            //database writes
                            SQLiteSaver.shared.addRow(
                                timestamp: unixTime,
                                dataType: DataType.dummy,
                                blob: bytes,
                                counter: i
                            )
                        }
                        
                        // For the demo we are forcing a new file.
                        // This does not work as the consumer is thread.
                        // This is called before consumer finishes processing,
                        // unless we wait 2 seconds.
                        //
                        // DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
                        //     SQLiteSaver.shared.flushDataToDb(forceNewFile: true)
                        // }
                    }
                }.padding(.top, 10)
                Button("Flush and create new file") {
                    Task {
                        SQLiteSaver.shared.flushDataToDb(forceNewFile: true)
                    }
                }.padding(.top, 10)
                
                Button("Print schedule bg task") {
                    Task { BackgroundScheduler.shared.printScheduledBackgroundTasks() }
                }.padding(.top, 10)
                
                Button("Upload All Files") {
                    Task {
                        // Same as the background task: seal the database before uploading.
                        SQLiteSaver.shared.flushDataToDb(forceNewFile: true)
                        await Uploader.shared.uploadFolder()
                    }
                }.padding(.top, 10)
                
                Button("Print log data") {
                    Task { self.printCurrentLogFile() }
                }.padding(.top, 10)
                
                Button("Get HealthKit data") {
                    Task {
                        HealthkitRecorder.shared.getHealthKitData()
                    }
                }.padding(.top, 10)

                // Proves reading Health doesn't use data up. Writes no file.
                Button("Check HealthKit reads keep data") {
                    runHealthReadCheck()
                }.padding(.top, 10)
                
                if CLLocationManager().authorizationStatus != .authorizedAlways {
                    Button("Always allow location") {
                        Task { showSettingsAlert = true }
                    }.padding(.top, 10)
                }
                
                if CLLocationManager().authorizationStatus == .authorizedAlways {
                    Text("Always allow location granted")
                        .padding(.top, 10)
                }
                
                Button("Log Out") {
                    onLogout()
                }.padding(.top, 10)
            }
        } // ScrollView
        .scrollDismissesKeyboard(.interactively)
        .padding()
        .alert("Motion Access Denied",
               isPresented: $showDeniedAlert,
               actions: {},
               message: { Text("Enable Motion & Fitness in Settings.") }
        )
        .alert("HealthKit read check",
               isPresented: Binding(get: { healthCheckResult != nil },
                                    set: { if !$0 { healthCheckResult = nil } }),
               actions: {},
               message: { Text(healthCheckResult ?? "") }
        )
        .alert("Location Access Required", isPresented: $showSettingsAlert) {
            Button("Open Settings") {
                guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
                UIApplication.shared.open(url)
            }
            Button("Not Now", role: .cancel) { }
        } message: {
            Text("Please open Settings and set location access to Always Allow so we can track your location in the background.")
        }
        .onLoad {
            checkMotionAndFitnessAuthorization()
            checkLocationAuthorization()
        }
        .onChange(of: scenePhase) { oldPhase, newPhase in
            if newPhase == .background {
                print("App moved to background")
                BackgroundScheduler.shared.scheduleAppRefresh()
                BackgroundScheduler.shared.scheduleBGProcessingTask()
                Logger.shared.append("App moved to background")
            } else if newPhase == .active {
                print("App moved to foreground")
                Logger.shared.append("App moved to foreground")
            } else if newPhase == .inactive {
                print("App is inactive")
                Logger.shared.append("App moved to inactive")
            }
        }
    }
    // ============================================================
    // MARK: - HealthKit
    // ============================================================

    private func getHealthKitData() {
        let daysRequested = 1
        //let metricsRequested: Set<SupportedMetric> = [.steps] // Empty = All
        let metricsRequested: Set<SupportedMetric> = [] // Empty = All
        
        print("Requesting \(daysRequested)-day historical refresh...")
        
        HKManager.refreshWithNewRange(days: 1, types:metricsRequested) { data in
            
            print("Success! Data received. Len: \(data.count), Days:\(daysRequested), Types:\(metricsRequested)")
                
                //here I need to open a file
                //This will create a file for the current day
                
                let hkDataLogger = HKDataLogger()
                let isFileOpenSuccesful = hkDataLogger.open()
                if isFileOpenSuccesful == true {
                    for (index, point) in data.enumerated() {
                        let hkDataPointString = formatRawString(
                            point,
                            unixStartStr: String(Int(point.startDate.timeIntervalSince1970)),
                            unixEndStr: String(Int(point.endDate.timeIntervalSince1970))
                        )
                        print("\(index) - \(hkDataPointString)")
                        print("")
                        
                        hkDataLogger.writeLine(hkDataPointString)
                    }
                    hkDataLogger.close()
                }
            
                    //close a file here
            
            }
        }
    
    func formatRawString(_ p: HealthKitManager.RawDataPoint, unixStartStr: String, unixEndStr: String) -> String {
        let dateStr      = p.startDate.formatted(.dateTime.month().day().hour().minute().second())
        let displayValue = p.value ?? 0.0
        let metaStr: String = {
            guard let md = p.metadata else { return "" }
            return md.map { key, value in
                "\(String(describing: key)):\(String(describing: value))"
            }
            .sorted()
            .joined(separator: "|")
        }()
        let durationMs = Int(p.duration * 1000)
        return "[\(dateStr)] |ID:\(p.id.uuidString)| TYPE:\(p.type) | VAL:\(displayValue) \(p.unit) | UNIX_START:\(unixStartStr) | UNIX_END:\(unixEndStr) | DUR:\(durationMs)ms | SRC:\(p.sourceName) | BID:\(p.bundleID) | DEV:\(p.deviceName ?? "NA") | MOD:\(p.deviceModel ?? "NA") | SW:\(p.softwareVer ?? "NA") | ID:\(p.id.uuidString) | META:{\(metaStr)}"
    }

    // ============================================================
    // MARK: - HealthKit read check
    // ============================================================

    /// Read 1 (Rabbi's getHealthKitData query) → Home-tile query → read 2.
    /// Every sample from read 1 should still be in read 2. The only allowed
    /// misses are samples that slid out of the rolling 24 h window meanwhile.
    private func runHealthReadCheck() {
        let manager = HealthkitRecorder.shared.HKManager
        healthCheckLog("started")

        manager.refreshWithNewRange(days: 1) { first in
            let firstSleep = Set(manager.sleepData.map(\.id))
            healthCheckLog("read 1: \(first.count) samples + \(firstSleep.count) sleep")

            SensorStatusStore.shared.refresh(force: true) {
                healthCheckLog("Home-tile query done")
                let secondStart = Date()

                manager.refreshWithNewRange(days: 1) { second in
                    let secondIDs = Set(second.map(\.id))
                    let secondSleep = Set(manager.sleepData.map(\.id))
                    let windowStart = Calendar.current.date(byAdding: .day, value: -1, to: secondStart)!
                        .addingTimeInterval(60)
                    let missing = first.filter { !secondIDs.contains($0.id) }
                    let lost = missing.filter { $0.startDate > windowStart }
                    let lostSleep = firstSleep.subtracting(secondSleep)

                    var lines = [lost.isEmpty && lostSleep.isEmpty
                                 ? "PASS: nothing from read 1 is missing in read 2."
                                 : "FAIL: \(lost.count) samples + \(lostSleep.count) sleep missing in read 2."]
                    if missing.count > lost.count {
                        lines.append("\(missing.count - lost.count) aged out of the 24 h window (expected).")
                    }
                    lines.append("")
                    let firstByType = Dictionary(grouping: first, by: \.type).mapValues(\.count)
                    let secondByType = Dictionary(grouping: second, by: \.type).mapValues(\.count)
                    for metric in SupportedMetric.allCases where metric != .sleep {
                        let a = firstByType[metric.rawValue] ?? 0, b = secondByType[metric.rawValue] ?? 0
                        lines.append("\(metric.rawValue): \(a) → \(b)")
                    }
                    lines.append("Sleep: \(firstSleep.count) → \(secondSleep.count)")
                    lines.append("(0 → 0 = no data in the last 24 h, or not authorized)")
                    lines.append("")
                    lines.append(contentsOf: healthKitFileSummary())

                    lines.forEach { healthCheckLog($0) }
                    healthCheckResult = lines.joined(separator: "\n")
                }
            }
        }
    }

    /// healthkit_ files saved by getHealthKitData, with line (sample) counts.
    private func healthKitFileSummary() -> [String] {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        var lines: [String] = []
        for folder in ["to-be-processed", "processed"] {
            let dir = docs.appendingPathComponent(folder)
            let files = ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [])
                .filter { $0.lastPathComponent.hasPrefix("healthkit_") }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
            lines.append("\(folder)/: \(files.isEmpty ? "no healthkit files" : "")")
            for file in files {
                let count = (try? String(contentsOf: file, encoding: .utf8))?
                    .split(separator: "\n").count ?? 0
                lines.append("  \(file.lastPathComponent): \(count) lines")
            }
        }
        return lines
    }

    private func healthCheckLog(_ line: String) {
        print("HKCheck: \(line)")
        Logger.shared.append("HKCheck: \(line)")
    }

    // ============================================================
    // MARK: - Helpers (preserved from GitHub)
    // ============================================================

    private func fetchRecordedData() async {
        AcclerometerRecorder.shared.fetchRecordedData1Min()
    }

    private func checkLocationAuthorization() {
        let status = CLLocationManager().authorizationStatus
        if status == .denied || status == .restricted {
            showSettingsAlert = true
        }
        if status == .authorizedWhenInUse {
            showSettingsAlert = true
        }
        if status == .notDetermined {
            AdaptiveLocationManager.shared.requestPermission()
        }
    }

    private func checkMotionAndFitnessAuthorization() {
        let status = CMMotionActivityManager.authorizationStatus()
        switch status {
        case .notDetermined:
            print("Motion & Fitness permission is not determined.")
            requestMotionPermission()
        case .authorized:
            print("Motion & Fitness permission is authorized.")
        case .denied:
            print("Motion & Fitness permission is denied.")
            showPermissionDeniedAlert()
        case .restricted:
            print("Motion & Fitness permission is restricted.")
        @unknown default:
            print("Unknown authorization status")
        }
    }

    func requestMotionPermission() {
        guard CMMotionActivityManager.isActivityAvailable() else { return }
        motionActivityManager.queryActivityStarting(from: Date(), to: Date(), to: .main) { _, _ in
            print("Motion permission requested.")
            DispatchQueue.main.async {
                let status = CMMotionActivityManager.authorizationStatus()
                switch status {
                case .authorized:
                    print("Motion permission granted")
                case .denied, .restricted:
                    print("Motion permission denied/restricted")
                case .notDetermined:
                    print("Motion permission not determined yet")
                @unknown default:
                    print("Default")
                }
            }
        }
    }

    func showPermissionDeniedAlert() {
        showDeniedAlert = true
    }

    func printCurrentLogFile() {
        print("Current log file:", Logger.shared.currentLogFilePath())
        if let logs = Logger.shared.readAll() {
            print(logs)
        }
    }

    func startBackgroundRecordingTask() {
        if CMSensorRecorder.isAccelerometerRecordingAvailable() {
            BackgroundScheduler.shared.scheduleBGProcessingTask()
        } else {
            print("Accelerometer recording not available on this device.")
        }
    }
}
