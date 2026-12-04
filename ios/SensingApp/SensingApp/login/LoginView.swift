//
//  LoginView.swift
//  SensingApp
//

import SwiftUI
import AuthenticationServices

// ============================================================
// MARK: - AuthLoginView Documentation
// ============================================================
//
// Root view: login screen → PermissionsFlowView (anything off) → MainAppView.
//
// Once per launch, before the first frame (init): detectReinstall() resets
// permissionsComplete on a fresh install (Keychain sentinel), then
// PermissionAudit.audit re-checks every permission and resets it if anything
// is off. Signing in again in the same launch re-audits; MainAppView re-audits
// on every foreground.
//
// AppDelegate must NOT call UNUserNotificationCenter.requestAuthorization():
// iOS shows that prompt once per install, and it belongs to the card.
//
// ============================================================

struct AuthLoginView: View {

    // MARK: - Auth Manager
    // Injected from SensingAppApp — do NOT declare @StateObject here
    @EnvironmentObject private var authManager: SecureAuthManager

    // MARK: - UI State
    @State private var isWorking = false
    @State private var appeared  = false

    // MARK: - Error State
    @State private var errorMessage: String?

    // MARK: - Permissions State
    @AppStorage("permissionsComplete") private var permissionsComplete = false

    // MARK: - Logo Assets
    private let logos   = ["uiuclogo", "uiclogo", "upennlogo", "osflogo"]
    private let columns = [GridItem(.flexible()), GridItem(.flexible())]

    private static let installSentinelKey = "journey_install_sentinel"

    // MARK: - Body
    var body: some View {
        Group {
            if authManager.isAuthenticated {
                if permissionsComplete {
                    MainAppView()
                } else {
                    PermissionsFlowView(onComplete: {})
                }
            } else {
                loginScreen
            }
        }
        // Signing in again in the same launch re-checks before MainAppView stays up.
        .onChange(of: authManager.isAuthenticated) { _, signedIn in
            if signedIn { Self.auditPermissions() }
        }
    }

    // MARK: - Login Screen UI
    private var loginScreen: some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color(red: 0.98, green: 0.95, blue: 0.91),
                    Color(red: 0.95, green: 0.91, blue: 0.88)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()

            ScrollView {
                VStack(spacing: 0) {

                    // ── Header ──────────────────────────────────────
                    VStack(spacing: 8) {
                        ZStack {
                            Circle()
                                .fill(
                                    LinearGradient(
                                        colors: [
                                            Color(red: 0.80, green: 0.65, blue: 0.58),
                                            Color(red: 0.72, green: 0.55, blue: 0.50)
                                        ],
                                        startPoint: .topLeading,
                                        endPoint: .bottomTrailing
                                    )
                                )
                                .frame(width: 72, height: 72)
                                .shadow(
                                    color: Color(red: 0.72, green: 0.55, blue: 0.50).opacity(0.35),
                                    radius: 12, y: 6
                                )
                            Image(systemName: "figure.walk.motion")
                                .font(.system(.largeTitle).weight(.medium))
                                .foregroundStyle(.white)
                        }
                        .padding(.bottom, 4)

                        Text("Journey")
                            .font(.journey(.largeTitle, weight: .bold))
                            .foregroundStyle(Color(red: 0.28, green: 0.22, blue: 0.20))

                        Text("Your recovery, one day at a time.")
                            .font(.journey(.subheadline, weight: .regular))
                            .foregroundStyle(Color(red: 0.50, green: 0.42, blue: 0.39))
                            .multilineTextAlignment(.center)
                    }
                    .padding(.top, 60)
                    .padding(.bottom, 36)
                    .opacity(appeared ? 1 : 0)
                    .offset(y: appeared ? 0 : -16)
                    .animation(.easeOut(duration: 0.55).delay(0.1), value: appeared)

                    // ── Sign In Card ─────────────────────────────────
                    VStack(spacing: 16) {

                        Text("Sign in securely with your Apple ID to access your recovery data.")
                            .font(.journey(.subheadline, weight: .regular))
                            .foregroundStyle(Color(red: 0.45, green: 0.37, blue: 0.34))
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 4)
                            .padding(.bottom, 4)

                        SignInWithAppleButton(.signIn) { request in
                            request.requestedScopes = [.fullName, .email]
                        } onCompletion: { result in
                            Task { await handleAppleSignIn(result: result) }
                        }
                        .signInWithAppleButtonStyle(.black)
                        .frame(height: 54)
                        .clipShape(RoundedRectangle(cornerRadius: 16))
                        .disabled(isWorking)
                        .opacity(isWorking ? 0.6 : 1.0)
                        .overlay {
                            if isWorking {
                                RoundedRectangle(cornerRadius: 16)
                                    .fill(Color.black.opacity(0.45))
                                ProgressView().tint(.white)
                            }
                        }

                        if let errorMessage {
                            HStack(spacing: 6) {
                                Image(systemName: "exclamationmark.circle.fill")
                                    .font(.system(.footnote))
                                Text(errorMessage)
                                    .font(.journey(.footnote))
                            }
                            .foregroundStyle(Color(red: 0.75, green: 0.25, blue: 0.22))
                            .padding(.horizontal, 4)
                            .transition(.opacity.combined(with: .move(edge: .top)))
                        }

                        #if DEBUG
                        Button("Skip Sign In (Debug)") {
                            Task {
                                try? await authManager.login(
                                    identityToken: "debug_token",
                                    fullName:      "Test User",
                                    appleUserID:   "debug_apple_user"
                                )
                            }
                        }
                        .font(.journey(.footnote))
                        .foregroundStyle(Color(red: 0.55, green: 0.47, blue: 0.44).opacity(0.7))
                        .padding(.top, 4)
                        #endif
                    }
                    .padding(24)
                    .background(
                        RoundedRectangle(cornerRadius: 24)
                            .fill(Color(red: 0.99, green: 0.97, blue: 0.95).opacity(0.9))
                            .shadow(
                                color: Color(red: 0.60, green: 0.45, blue: 0.40).opacity(0.12),
                                radius: 20, y: 8
                            )
                    )
                    .padding(.horizontal, 24)
                    .opacity(appeared ? 1 : 0)
                    .offset(y: appeared ? 0 : 20)
                    .animation(.easeOut(duration: 0.55).delay(0.25), value: appeared)

                    Spacer().frame(height: 40)

                    // ── Institution Logos ────────────────────────────
                    VStack(spacing: 12) {
                        Text("A multi-institution research study")
                            .font(.journey(.caption, weight: .medium))
                            .foregroundStyle(Color(red: 0.55, green: 0.47, blue: 0.44))

                        LazyVGrid(columns: columns, spacing: 16) {
                            ForEach(logos, id: \.self) { logo in
                                ZStack {
                                    RoundedRectangle(cornerRadius: 14)
                                        .fill(Color.white)
                                        .shadow(
                                            color: Color(red: 0.60, green: 0.45, blue: 0.40).opacity(0.08),
                                            radius: 6, y: 2
                                        )
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 14)
                                                .strokeBorder(
                                                    Color(red: 0.80, green: 0.70, blue: 0.66).opacity(0.35),
                                                    lineWidth: 0.5
                                                )
                                        )
                                    Image(logo)
                                        .resizable()
                                        .scaledToFit()
                                        .padding(6)
                                }
                                .frame(maxWidth: .infinity)
                                .frame(height: 64)
                            }
                        }
                        .padding(.horizontal, 32)
                    }
                    .opacity(appeared ? 1 : 0)
                    .animation(.easeOut(duration: 0.55).delay(0.4), value: appeared)

                    Spacer().frame(height: 40)
                }
            }
        }
        .onAppear { appeared = true }
        .animation(.default, value: errorMessage)
    }

    // MARK: - Launch checks
    // Once per launch, before the first frame: a signed-in launch never shows
    // the login screen, and a revoked permission must not flash MainAppView
    // (it starts collection and Health queries on appear).
    private static var didRunLaunchChecks = false

    init() {
        guard !Self.didRunLaunchChecks else { return }
        Self.didRunLaunchChecks = true
        Self.detectReinstall()     // must run before the audit
        Self.auditPermissions()
    }

    // MARK: - Reinstall Detection
    private static func detectReinstall() {
        let sentinel = KeychainManager.shared.read(key: installSentinelKey)
        if sentinel == nil {
            UserDefaults.standard.set(false, forKey: "permissionsComplete")
            KeychainManager.shared.save(
                key:  installSentinelKey,
                data: Data("installed".utf8)
            )
        }
    }

    // MARK: - Permission Audit
    // Re-checks every permission (PermissionAudit). Anything off resets
    // permissionsComplete, which routes back to its card.
    private static func auditPermissions() {
        PermissionAudit.audit { UserDefaults.standard.set(false, forKey: "permissionsComplete") }
    }

    // MARK: - Apple Sign In Handler
    private func handleAppleSignIn(result: Result<ASAuthorization, Error>) async {
        errorMessage = nil
        isWorking    = true
        defer { isWorking = false }

        switch result {
        case .failure(let error):
            let asError = error as? ASAuthorizationError
            if asError?.code != .canceled {
                errorMessage = "Sign in failed. Please try again."
            }
            return

        case .success(let authorization):
            guard let credential = authorization.credential as? ASAuthorizationAppleIDCredential else {
                errorMessage = "Sign in failed. Please try again."
                return
            }

            guard
                let tokenData     = credential.identityToken,
                let identityToken = String(data: tokenData, encoding: .utf8)
            else {
                errorMessage = "Sign in failed. Could not read Apple token."
                return
            }

            let fullNameString = [
                credential.fullName?.givenName,
                credential.fullName?.familyName
            ].compactMap { $0 }.joined(separator: " ")
            let fullName: String? = fullNameString.isEmpty ? nil : fullNameString

            let appleUserID = credential.user

            do {
                try await authManager.login(
                    identityToken: identityToken,
                    fullName:      fullName,
                    appleUserID:   appleUserID
                )
            } catch let error as AuthError {
                errorMessage = error.errorDescription
            } catch {
                errorMessage = "Something went wrong. Please try again."
            }
        }
    }
}

#Preview {
    AuthLoginView()
        .environmentObject(SecureAuthManager())
}
