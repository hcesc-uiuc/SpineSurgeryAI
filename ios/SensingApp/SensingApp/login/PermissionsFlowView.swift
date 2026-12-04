//
//  PermissionsFlowView.swift
//  SensingApp
//

import SwiftUI
import CoreMotion
import CoreLocation
import HealthKit
import UserNotifications
import SensorKit

// One card per permission that is off (PermissionAudit.isGranted), shown whenever
// permissionsComplete is false: first install, reinstall, or anything turned off
// later (launch audit in AuthLoginView, foreground audit in MainAppView).
// A card never lets the patient past while its permission is off, and re-checks
// when the app comes back from Settings. Health is last (biggest sheet).
// The notification prompt lives only here: iOS shows it once per install.

// MARK: - Permission Model

enum JourneyPermission: CaseIterable, Identifiable {
    
    // Health stays last (biggest sheet). Background refresh has no prompt, only Settings.
    case motion, location, sensorKit, notifications, backgroundRefresh, health

    var id: Self { self }

    var icon: String {
        switch self {
        case .motion:            return "figure.walk.motion"
        case .location:          return "location.fill"
        case .sensorKit:         return "iphone.radiowaves.left.and.right"
        case .notifications:     return "bell.fill"
        case .backgroundRefresh: return "arrow.triangle.2.circlepath"
        case .health:            return "heart.fill"
        }
    }

    var iconColor: Color {
        switch self {
        case .motion:            return Color(red: 0.80, green: 0.65, blue: 0.58)
        case .location:          return Color(red: 0.42, green: 0.62, blue: 0.55)
        case .sensorKit:         return Color(red: 0.38, green: 0.55, blue: 0.75)
        case .notifications:     return Color(red: 0.55, green: 0.48, blue: 0.75)
        case .backgroundRefresh: return Color(red: 0.62, green: 0.52, blue: 0.40)
        case .health:            return Color(red: 0.80, green: 0.35, blue: 0.38)
        }
    }

    var title: String {
        switch self {
        case .motion:            return "Motion & Activity"
        case .location:          return "Location Access"
        case .sensorKit:         return "Device Sensors"
        case .notifications:     return "Reminders"
        case .backgroundRefresh: return "Background Refresh"
        case .health:            return "Health Data"
        }
    }

    var headline: String {
        switch self {
            case .motion:            return "Track your movement patterns"
            case .location:          return "Understand your daily activity"
            case .sensorKit:         return "Capture device signals"
            case .notifications:     return "Stay on top of your recovery"
            case .backgroundRefresh: return "Keep collecting while you're away"
            case .health:            return "Connect with your health metrics"
        }
    }

    /// No system prompt exists: the card only sends the patient to Settings.
    var settingsOnly: Bool { self == .backgroundRefresh }

    var explanation: String {
        switch self {
        case .motion:
            return "Your phone's motion sensors help us track walking patterns and physical activity during your recovery, giving your care team valuable insight into your progress."
        case .location:
            return "Location data helps us understand how much you're moving around day-to-day. This is used only for research purposes and is never shared outside the study."
        
        case .sensorKit:
            return "Your iPhone and Apple Watch sensors show how you move, sleep and use your phone as you recover, including typing, messaging and call activity. We only collect counts and timing, never what you type, say or read. Please allow every sensor on the next screen; the study needs all of them."
        
        case .notifications:
            return "We'll send gentle daily reminders for check-ins and surveys so you are always aware of what to expect."
        case .backgroundRefresh:
            return "Background App Refresh lets Journey save and send your study data while you're not using the app. Without it, days of data can go missing. Turn it on in Settings › General › Background App Refresh, and make sure Journey is on in \(settingsPath)."
        case .health:
            return "Connecting to Apple Health lets us read step counts, heart rate, sleep and other metrics that paint a fuller picture of your recovery journey. Please turn on every category; the study needs all of them. You can review this anytime in Settings › Health access."
        }
    }

    /// Where to turn it on, starting from the Settings home screen: iOS 26
    /// ignores the app-settings link and opens Settings at its home page.
    var settingsPath: String {
        switch self {
        case .motion:        return "Settings › Apps › Journey › Motion & Fitness"
        case .location:      return "Settings › Apps › Journey › Location › Always"
        case .sensorKit:     return "Settings › Privacy & Security › Research Sensor & Usage Data › Journey"
        case .notifications: return "Settings › Apps › Journey › Notifications"
        case .backgroundRefresh: return "Settings › Apps › Journey › Background App Refresh"
        case .health:        return "the Health app › your profile picture › Apps › Journey"
        }
    }
}

// MARK: - Permissions Flow Coordinator

struct PermissionsFlowView: View {

    @AppStorage("permissionsComplete") private var permissionsComplete = false

    @State private var permissions: [JourneyPermission] = []
    @State private var currentIndex       = 0
    @State private var showingDeniedAlert = false
    @State private var cardAppeared       = false

    // Location Always-On state
    @State private var showingAlwaysLocationPrompt = false
    @State private var locationRequester: LocationPermissionRequester?   // kept alive while a prompt is up
    // iOS shows the "Change to Always Allow" prompt once per install; after that, Settings.
    @AppStorage("journey_always_upgrade_asked") private var alwaysUpgradeAsked = false

    private let healthStore     = HKHealthStore()

    @Environment(\.scenePhase) private var scenePhase
    @State private var requestInFlight     = false   // a system prompt is up; don't re-check
    @State private var advancing           = false   // moving to the next card
    @State private var sensorsOff: [SRSensor] = []   // SensorKit card: sensors to turn on in Settings
    @State private var stillOff            = false
    @State private var showingContactAlert = false

    var onComplete: () -> Void

    #if DEBUG
    /// Previews only: pins the flow to the SensorKit card with these sensors off
    /// ([] = the first-ask card). SensorKit can't run in the simulator.
    var previewSensorsOff: [SRSensor]? = nil
    #endif

    /// The card on screen; nil once the flow is done.
    private var current: JourneyPermission? {
        permissions.indices.contains(currentIndex) ? permissions[currentIndex] : nil
    }

    var body: some View {
        ZStack {
            CreamBackground()

            VStack(spacing: 0) {
                progressDots
                    // A single dot carries no information — hide it when only
                    // one card is shown, keeping opacity so layout doesn't shift.
                    .opacity(permissions.count > 1 ? 1 : 0)
                    .padding(.top, 60)
                    .padding(.bottom, 32)

                if let permission = current {
                    // Scrolls: the SensorKit list can outgrow the screen at large text sizes.
                    ScrollView {
                        permissionCard(for: permission)
                            .id(currentIndex)
                            .opacity(cardAppeared ? 1 : 0)
                            .offset(y: cardAppeared ? 0 : 30)
                            .animation(.spring(response: 0.5, dampingFraction: 0.82), value: cardAppeared)
                            .padding(.bottom, 24)
                    }
                    .scrollBounceBehavior(.basedOnSize)
                }

                Spacer()
            }
        }
        .preferredColorScheme(.light)
        .onAppear {
            // Only the permissions that are off get a card.
            permissions = JourneyPermission.allCases.filter { !PermissionAudit.isGranted($0) }
            #if DEBUG
            if previewSensorsOff != nil { permissions = [.sensorKit] }
            #endif
            if permissions.isEmpty {
                permissionsComplete = true
                onComplete()
                return
            }
            currentIndex = 0
            triggerCardAppear()
        }
        .onChange(of: scenePhase) { _, phase in
            // Back from Settings: advance if the permission is on again.
            if phase == .active { recheckCurrentCard() }
        }
        .alert("Permission Required", isPresented: $showingDeniedAlert) {
            Button("Open Settings") { openAppSettings(for: current) }
            Button("Not Now", role: .cancel) { }
        } message: {
            Text("Journey needs \(current?.title ?? "") access to continue. Turn it on in \(current?.settingsPath ?? "Settings"), then come back to the app.")
        }
        .sheet(isPresented: $showingAlwaysLocationPrompt) {
            AlwaysLocationPromptView(
                canAskInApp: !alwaysUpgradeAsked,
                onAskAlways: requestAlwaysUpgrade,
                // The sheet stays open so "I've updated it" is there on return.
                onOpenSettings: { openAppSettings() },
                onCheckAgain: { recheckCurrentCard() }   // closes the sheet once it's Always
            )
            .presentationDetents([.large])
            .presentationCornerRadius(28)
            .interactiveDismissDisabled(true)
            .preferredColorScheme(.light)
        }
    }

    // MARK: - Progress Dots
    private var progressDots: some View {
        HStack(spacing: 8) {
            ForEach(0..<permissions.count, id: \.self) { i in
                Capsule()
                    .fill(i <= currentIndex
                          ? Color(red: 0.42, green: 0.62, blue: 0.55)
                          : Color(red: 0.80, green: 0.70, blue: 0.66).opacity(0.4))
                    .frame(width: i == currentIndex ? 24 : 8, height: 8)
                    .animation(.spring(response: 0.4, dampingFraction: 0.7), value: currentIndex)
            }
        }
    }

    // MARK: - Permission Card
    private func permissionCard(for permission: JourneyPermission) -> some View {
        VStack(spacing: 28) {
            ZStack {
                Circle()
                    .fill(permission.iconColor.opacity(0.15))
                    .frame(width: 100, height: 100)
                Circle()
                    .fill(
                        LinearGradient(
                            colors: [permission.iconColor, permission.iconColor.opacity(0.75)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(width: 76, height: 76)
                    .shadow(color: permission.iconColor.opacity(0.4), radius: 14, y: 6)
                Image(systemName: permission.icon)
                    .font(.system(.largeTitle).weight(.medium))
                    .foregroundStyle(.white)
            }

            VStack(spacing: 10) {
                // Hide the step counter when only a single card is shown
                // (e.g. one revoked permission) — "Step 1 of 1" is noise.
                if permissions.count > 1 {
                    Text("Step \(currentIndex + 1) of \(permissions.count)")
                        .font(.journey(.caption, weight: .semibold))
                        .foregroundStyle(Color(red: 0.55, green: 0.47, blue: 0.44))
                        .tracking(1.2)
                        .textCase(.uppercase)
                }

                Text(permission.title)
                    .font(.journey(.title, weight: .bold))
                    .foregroundStyle(Color(red: 0.28, green: 0.22, blue: 0.20))
                    .multilineTextAlignment(.center)

                Text(headline(for: permission))
                    .font(.journey(.body, weight: .medium))
                    .foregroundStyle(Color(red: 0.42, green: 0.62, blue: 0.55))
                    .multilineTextAlignment(.center)

                if showsSensorList(permission) {
                    sensorsOffList
                } else {
                    Text(permission.explanation)
                        .font(.journey(.subheadline))
                        .foregroundStyle(Color(red: 0.40, green: 0.32, blue: 0.29).opacity(0.85))
                        .multilineTextAlignment(.center)
                        .lineSpacing(4)
                        .padding(.horizontal, 8)
                        .padding(.top, 4)
                    if permission.settingsOnly && stillOff {
                        Text("It's still off. Check both switches, then come back.")
                            .font(.journey(.footnote, weight: .semibold))
                            .foregroundStyle(Color(red: 0.75, green: 0.25, blue: 0.22))
                            .multilineTextAlignment(.center)
                    }
                }
            }

            VStack(spacing: 14) {
                if showsSensorList(permission) || permission.settingsOnly {
                    primaryButton("Open Settings", color: permission.iconColor) { openAppSettings() }
                    Button(permission.settingsOnly ? "I've turned it on" : "I've turned them on") {
                        recheckCurrentCard(userTapped: true)
                    }
                        .font(.journey(.callout, weight: .semibold))
                        .foregroundStyle(permission.iconColor)
                } else {
                    primaryButton("Allow Access", color: permission.iconColor,
                                  action: requestCurrentPermission)
                }

                Button("Contact study team") { showingContactAlert = true }
                    .font(.journey(.footnote, weight: .medium))
                    .foregroundStyle(Color(red: 0.55, green: 0.47, blue: 0.44))
                    .alert("Contact your study team", isPresented: $showingContactAlert) {
                        Button("OK", role: .cancel) { }
                    } message: {
                        Text(StudyContact.message)
                    }
            }
            .padding(.top, 4)
        }
        .padding(28)
        .background(
            RoundedRectangle(cornerRadius: 28)
                .fill(Color(red: 0.99, green: 0.97, blue: 0.95).opacity(0.95))
                .shadow(color: Color(red: 0.60, green: 0.45, blue: 0.40).opacity(0.12), radius: 24, y: 10)
        )
        .padding(.horizontal, 24)
    }

    private func primaryButton(_ label: String, color: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(.journey(.body, weight: .semibold))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)
                .background(
                    LinearGradient(
                        colors: [color, color.opacity(0.80)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .clipShape(RoundedRectangle(cornerRadius: 16))
                .shadow(color: color.opacity(0.35), radius: 10, y: 5)
        }
    }

    // MARK: - SensorKit "turned off" list

    /// The SensorKit card switches to a list once the system sheet can no longer
    /// be shown, i.e. every remaining sensor was turned off rather than undecided.
    private func showsSensorList(_ permission: JourneyPermission) -> Bool {
        permission == .sensorKit && !sensorsOff.isEmpty
    }

    private func headline(for permission: JourneyPermission) -> String {
        guard showsSensorList(permission) else { return permission.headline }
        return sensorsOff.count == 1 ? "1 sensor is turned off" : "\(sensorsOff.count) sensors are turned off"
    }

    private var sensorsOffList: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(sensorsOff.sorted { $0.consentName < $1.consentName }, id: \.rawValue) { sensor in
                VStack(alignment: .leading, spacing: 2) {
                    Text(sensor.consentName)
                        .font(.journey(.subheadline, weight: .semibold))
                        .foregroundStyle(Color(red: 0.28, green: 0.22, blue: 0.20))
                    Text(sensor.consentDetail)
                        .font(.journey(.footnote))
                        .foregroundStyle(Color(red: 0.40, green: 0.32, blue: 0.29).opacity(0.85))
                }
                .accessibilityElement(children: .combine)
            }

            Text("The study needs every sensor on. To turn them back on, open \(JourneyPermission.sensorKit.settingsPath).")
                .font(.journey(.footnote))
                .foregroundStyle(Color(red: 0.40, green: 0.32, blue: 0.29))
                .lineSpacing(3)
                .padding(.top, 4)

            if stillOff {
                Text("Some sensors are still off. Check each switch, then come back.")
                    .font(.journey(.footnote, weight: .semibold))
                    .foregroundStyle(Color(red: 0.75, green: 0.25, blue: 0.22))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 4)
    }

    private func refreshSensorKitState() {
        #if DEBUG
        if let previewSensorsOff { sensorsOff = previewSensorsOff; return }
        #endif
        sensorsOff = SensorKitSnapshot.current().turnedOff
    }

    /// Re-checks the card on screen (back from Settings, or "I've turned them on").
    private func recheckCurrentCard(userTapped: Bool = false) {
        guard let permission = current, cardAppeared, !requestInFlight else { return }
        #if DEBUG
        // The simulator reports SensorKit as granted; a preview must stay on the card.
        if previewSensorsOff != nil { stillOff = userTapped; return }
        #endif
        Task {
            if permission == .notifications { await PermissionAudit.syncNotificationsFlag() }
            guard !advancing, current == permission else { return }
            if PermissionAudit.isGranted(permission) {
                showingDeniedAlert = false
                showingAlwaysLocationPrompt = false
                advanceToNext()
            } else {
                if permission == .sensorKit { refreshSensorKitState() }
                stillOff = userTapped   // only the SensorKit list and Settings-only cards show it
            }
        }
    }

    // MARK: - Request Coordinator
    private func requestCurrentPermission() {
        guard let permission = current, !requestInFlight, !advancing else { return }
        if PermissionAudit.isGranted(permission) { return advanceToNext() }

        requestInFlight = true
        Task {
            let granted: Bool
            switch permission {
            case .motion:            granted = await requestMotion()
            case .location:          granted = await requestLocation()
            case .sensorKit:         granted = await requestSensorKit()
            case .notifications:     granted = await requestNotifications()
            case .health:            granted = await requestHealth()
            case .backgroundRefresh: granted = false   // Settings-only card, never asked here
            }
            requestInFlight = false
            if granted {
                advanceToNext()
            } else if permission == .location, CLLocationManager().authorizationStatus == .authorizedWhenInUse {
                showingAlwaysLocationPrompt = true   // "While Using" picked (now or earlier): ask for Always
            } else if permission == .sensorKit, !SensorKitSnapshot.current().hasUndecided {
                refreshSensorKitState()              // some sensors switched off in the sheet: list them
            } else {
                showingDeniedAlert = true
            }
        }
    }

    // MARK: - Advance Logic
    private func advanceToNext() {
        // Once per card: a double-tap or a re-check racing a request must not skip one.
        guard !advancing else { return }
        advancing = true
        let from = currentIndex
        // Only reached once the current permission is on.
        if current == .sensorKit { PermissionAudit.sensorKitDidBecomeGranted() }
        cardAppeared = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            defer { advancing = false }
            // Skip any later card whose permission came on meanwhile.
            if let next = (from + 1 ..< permissions.count).first(where: { !PermissionAudit.isGranted(permissions[$0]) }) {
                currentIndex = next
                triggerCardAppear()
            } else {
                permissionsComplete = true
                onComplete()
            }
        }
    }

    private func triggerCardAppear() {
        stillOff = false
        if current == .sensorKit { refreshSensorKitState() }
        cardAppeared = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            cardAppeared = true
        }
    }

    // MARK: - Permission Handlers

    /// Motion — a history query shows the system dialog, and its handler runs
    /// only once the dialog is answered (a fixed wait raised a false "denied"
    /// alert when the patient took longer). Simulator has no motion hardware.
    private func requestMotion() async -> Bool {
        guard CMMotionActivityManager.isActivityAvailable() else { return true }
        guard CMMotionActivityManager.authorizationStatus() == .notDetermined else {
            return CMMotionActivityManager.authorizationStatus() == .authorized
        }
        return await withCheckedContinuation { continuation in
            let manager = CMMotionActivityManager()
            let now = Date()
            manager.queryActivityStarting(from: now, to: now, to: .main) { _, _ in
                _ = manager   // keep the manager alive until the dialog is answered
                continuation.resume(returning: CMMotionActivityManager.authorizationStatus() == .authorized)
            }
        }
    }

    /// Location needs Always. From not-determined this asks for While Using, never
    /// Always: asking for Always there grants *provisional* Always, which skips the
    /// upgrade sheet and silently drops back later. While Using then opens the
    /// AlwaysLocationPromptView (requestCurrentPermission).
    private func requestLocation() async -> Bool {
        guard CLLocationManager().authorizationStatus == .notDetermined else {
            return PermissionAudit.isGranted(.location)
        }
        return await withCheckedContinuation { cont in
            let requester = LocationPermissionRequester()
            locationRequester = requester
            requester.request(always: false) {
                locationRequester = nil
                cont.resume(returning: PermissionAudit.isGranted(.location))
            }
        }
    }

    /// SensorKit — requests every required sensor (SensorKitRegistry).
    /// Skipped entirely on simulator (no hardware, no Settings entry).
    /// NOTE: Requires com.apple.developer.sensorkit.reader entitlement.
    /// Granted means every required sensor is on; a partial grant returns false
    /// and the card switches to its "turned off" list.
    private func requestSensorKit() async -> Bool {
        #if targetEnvironment(simulator)
        return true
        #else
        return await withCheckedContinuation { continuation in
            SensorKitRegistry.requestAuthorization { error in
                DispatchQueue.main.async {
                    // Mash's standalone readers gate on this flag; an error leaves it alone.
                    if let flag = PermissionAudit.sensorKitFlag(afterRequestError: error) {
                        UserDefaults.standard.set(flag.rawValue, forKey: PermissionAudit.sensorKitFlagKey)
                    } else if let error {
                        PermissionAudit.log("SensorKit auth error (flag kept): \(error)")
                    }

                    let snapshot = SensorKitSnapshot.current()
                    if !snapshot.allOn { PermissionAudit.log(snapshot.summary) }
                    let granted = snapshot.allOn
                    // Record what was allowed while the card waits for the rest.
                    if !granted { SensorKitRegistry.startAllRecording(checkAuthorization: true) }
                    continuation.resume(returning: granted)
                }
            }
        }
        #endif
    }

    /// Notifications — only a never-asked status can show the prompt; the
    /// sync flag (PermissionAudit) is refreshed either way.
    private func requestNotifications() async -> Bool {
        let center = UNUserNotificationCenter.current()
        if await center.notificationSettings().authorizationStatus == .notDetermined,
           (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) == true {
            UIApplication.shared.registerForRemoteNotifications()
        }
        await PermissionAudit.syncNotificationsFlag()
        return PermissionAudit.isGranted(.notifications)
    }

    /// Health — Apple's sheet. It succeeds whatever the patient picks (read
    /// denials are hidden), so only an error counts as not granted.
    private func requestHealth() async -> Bool {
        guard HKHealthStore.isHealthDataAvailable() else { return false }
        do {
            try await healthStore.requestAuthorization(toShare: [], read: PermissionAudit.healthReadTypes)
            return true
        } catch {
            PermissionAudit.log("HealthKit auth error: \(error)")
            return false
        }
    }

    /// From While Using, iOS can show its own "Change to Always Allow" prompt, so
    /// no trip to Settings is needed. Re-checks as soon as the answer lands.
    private func requestAlwaysUpgrade() {
        alwaysUpgradeAsked = true
        let requester = LocationPermissionRequester()
        locationRequester = requester
        requester.request(always: true) { recheckCurrentCard() }
    }

    private func openAppSettings(for permission: JourneyPermission? = nil) {
        let link = permission == .notifications ? UIApplication.openNotificationSettingsURLString
                                                : UIApplication.openSettingsURLString
        if let url = URL(string: link) { UIApplication.shared.open(url) }
    }
}

#if DEBUG
#Preview("SensorKit – first ask") {
    PermissionsFlowView(onComplete: {}, previewSensorsOff: [])
}

#Preview("SensorKit – sensors turned off") {
    PermissionsFlowView(onComplete: {},
                        previewSensorsOff: [.keyboardMetrics, .messagesUsageReport, .heartRate])
}

#Preview("Full flow (simulator skips SensorKit)") {
    PermissionsFlowView(onComplete: {})
}
#endif

// MARK: - Always Location Prompt View

struct AlwaysLocationPromptView: View {
    var canAskInApp:    Bool          // iOS's own upgrade prompt is still available
    var onAskAlways:    () -> Void
    var onOpenSettings: () -> Void
    var onCheckAgain:   () -> Void

    var body: some View {
        ZStack {
            CreamBackground()

            VStack(spacing: 28) {
                ZStack {
                    Circle()
                        .fill(Color(red: 0.42, green: 0.62, blue: 0.55).opacity(0.15))
                        .frame(width: 90, height: 90)
                    Circle()
                        .fill(
                            LinearGradient(
                                colors: [
                                    Color(red: 0.42, green: 0.62, blue: 0.55),
                                    Color(red: 0.34, green: 0.54, blue: 0.48)
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .frame(width: 68, height: 68)
                        .shadow(color: Color(red: 0.42, green: 0.62, blue: 0.55).opacity(0.4), radius: 12, y: 5)
                    Image(systemName: "location.fill")
                        .font(.system(.title).weight(.medium))
                        .foregroundStyle(.white)
                }

                VStack(spacing: 10) {
                    Text("One more step")
                        .font(.journey(.title, weight: .bold))
                        .foregroundStyle(Color(red: 0.28, green: 0.22, blue: 0.20))
                    Text("Always On location is required")
                        .font(.journey(.callout, weight: .medium))
                        .foregroundStyle(Color(red: 0.42, green: 0.62, blue: 0.55))
                    Text("To accurately track your recovery, Journey needs location access even when the app is in the background. Please update this setting now — it only takes a few seconds.")
                        .font(.journey(.subheadline))
                        .foregroundStyle(Color(red: 0.40, green: 0.32, blue: 0.29).opacity(0.85))
                        .multilineTextAlignment(.center)
                        .lineSpacing(4)
                        .padding(.horizontal, 8)
                }

                // Settings opens at its home page on iOS 26, so the steps start there.
                VStack(alignment: .leading, spacing: 10) {
                    if canAskInApp {
                        instructionStep(number: "1", text: "Tap \"Change to Always\" below")
                        instructionStep(number: "2", text: "Choose \"Change to Always Allow\"")
                    } else {
                        instructionStep(number: "1", text: "Tap \"Open Settings\" below")
                        instructionStep(number: "2", text: "Tap \"Apps\", then \"Journey\"")
                        instructionStep(number: "3", text: "Tap \"Location\", then \"Always\"")
                        instructionStep(number: "4", text: "Come back to Journey")
                    }
                }
                .padding(16)
                .background(RoundedRectangle(cornerRadius: 16).fill(Color.white.opacity(0.6)))

                VStack(spacing: 10) {
                    Button(action: canAskInApp ? onAskAlways : onOpenSettings) {
                        Text(canAskInApp ? "Change to Always" : "Open Settings")
                            .font(.journey(.body, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 16)
                            .background(
                                LinearGradient(
                                    colors: [
                                        Color(red: 0.42, green: 0.62, blue: 0.55),
                                        Color(red: 0.34, green: 0.54, blue: 0.48)
                                    ],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                            )
                            .clipShape(RoundedRectangle(cornerRadius: 16))
                            .shadow(color: Color(red: 0.42, green: 0.62, blue: 0.55).opacity(0.35), radius: 10, y: 5)
                    }

                    if !canAskInApp {
                        Button(action: onCheckAgain) {
                            Text("I've updated it")
                                .font(.journey(.callout, weight: .medium))
                                .foregroundStyle(Color(red: 0.42, green: 0.62, blue: 0.55))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 14)
                                .background(
                                    RoundedRectangle(cornerRadius: 16)
                                        .fill(Color(red: 0.42, green: 0.62, blue: 0.55).opacity(0.10))
                                )
                        }
                    }
                }
            }
            .padding(28)
        }
        .preferredColorScheme(.light)
    }

    private func instructionStep(number: String, text: String) -> some View {
        HStack(spacing: 12) {
            ZStack {
                Circle()
                    .fill(Color(red: 0.42, green: 0.62, blue: 0.55))
                    .frame(width: 26, height: 26)
                Text(number)
                    .font(.journey(.footnote, weight: .bold))
                    .foregroundStyle(.white)
            }
            Text(text)
                .font(.journey(.subheadline))
                .foregroundStyle(Color(red: 0.28, green: 0.22, blue: 0.20))
            Spacer()
        }
    }
}

/// The warm gradient behind the cards and the Always-location sheet.
private struct CreamBackground: View {
    var body: some View {
        LinearGradient(colors: [Color(red: 0.98, green: 0.95, blue: 0.91),
                                Color(red: 0.95, green: 0.91, blue: 0.88)],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
            .ignoresSafeArea()
    }
}

// MARK: - Location Permission Requester

/// Shows one iOS location prompt and calls back once, when the answer changes the
/// status. Keep it alive (the manager is its delegate) until then. Keeping
/// "While Using" on the Always upgrade changes nothing, so no call back.
final class LocationPermissionRequester: NSObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    private var startStatus = CLAuthorizationStatus.notDetermined
    private var completion: (() -> Void)?

    func request(always: Bool, completion: @escaping () -> Void) {
        self.completion = completion
        startStatus = manager.authorizationStatus
        manager.delegate = self   // iOS calls back right away with the unchanged status
        if always { manager.requestAlwaysAuthorization() } else { manager.requestWhenInUseAuthorization() }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        guard manager.authorizationStatus != startStatus else { return }
        completion?()
        completion = nil
    }
}

// MARK: - Study contact

/// Shown by every card's "Contact study team". The coordinator's real details
/// are still a placeholder (same as Settings › Help & Support).
enum StudyContact {
    static let message = "Questions about the data we collect, or don't want to share it? Your study coordinator can help. Their contact details were provided by your care team."
}
