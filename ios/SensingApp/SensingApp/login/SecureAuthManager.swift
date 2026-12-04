//
//  SecureAuthManager.swift
//  SensingApp
//

import Foundation
import SwiftUI
internal import Combine

// ============================================================
// MARK: - SecureAuthManager Overview
// ============================================================
//
// PURPOSE:
// Manages all authentication state and network auth calls for
// the Journey app. Handles Apple Sign In login, logout, token
// storage, silent token refresh, and authenticated API requests.
//
// ARCHITECTURE:
// Token-based auth using two JWTs issued by the Journey backend
// after it verifies Apple's identity token:
//
//   ACCESS TOKEN  — short-lived (15 min)
//                   attached to every API request as a Bearer token
//                   stored in Keychain
//
//   REFRESH TOKEN — long-lived (365 days)
//                   used only to silently obtain a new access token
//                   stored in Keychain
//
// FLOW:
//   1. Patient taps "Sign in with Apple"
//   2. Apple returns a one-time identity token (JWT)
//   3. App sends { identity_token } to POST /auth/login
//   4. Backend verifies our access code and returns { access_token, refresh_token }
//   5. Both tokens stored securely in iOS Keychain via KeychainManager
//   6. Every subsequent API call uses access token as Bearer header
//   7. On app relaunch, silentRefresh() restores session automatically
//   8. On 401 from any API call → refresh access token → retry once
//   9. If refresh returns 401 invalid_grant → fully expired → force login
//  10. Logout calls POST /auth/logout (invalidates refresh token server-side)
//      then clears all tokens from Keychain
//
// IMPORTANT — ANONYMITY:
//   The patient's name is never stored or transmitted. At login the app
//   derives a stable, one-way SHA-256 hash of Apple's per-user identifier
//   (ParticipantID) and tags all uploaded data with it, so a participant's
//   data links correctly in the backend without revealing who they are.
//
// ============================================================

// ============================================================
// MARK: - DEMO MODE
// ============================================================
// TEMPORARY — for simulator/testing use only while server is not ready.
//
// When true: Apple Sign In still fires on-device but the backend
// call is bypassed — isAuthenticated flips to true immediately.
// No tokens are stored in Keychain during demo mode.
//
// TO REMOVE FOR PRODUCTION (3 steps):
//   1. Delete the three lines below (demoMode declaration)
//   2. Delete the demo block inside login(identityToken:fullName:appleUserID:)
//   3. Delete the demo guard inside logout()
private let demoMode = false
// ============================================================

// MARK: - Backend Error Response
//
// The backend returns { "error": "some_code" } on all auth failures.
// We decode this to distinguish invalid_grant (session dead) from
// token_expired (just needs refresh).
private struct BackendErrorResponse: Decodable {
    let error: String
}

// MARK: - Token Response Models

struct AuthTokenResponse: Codable {
    let accessToken: String
    let refreshToken: String
    enum CodingKeys: String, CodingKey {
        case accessToken  = "access_token"
        case refreshToken = "refresh_token"
    }
}

// Refresh only returns a new access token — refresh token is unchanged
private struct RefreshTokenResponse: Decodable {
    let accessToken: String
    enum CodingKeys: String, CodingKey {
        case accessToken = "access_token"
    }
}

// MARK: - Auth Error

enum AuthError: LocalizedError {
    case invalidToken            // Apple identity token rejected by backend (400/401)
    case networkError(String)    // URLSession failure — no connection etc.
    case tokenExpired            // Access token expired and refresh failed
    case noRefreshToken          // No stored session — must log in fresh
    case serverError(Int)        // Unexpected HTTP status from server
    case decodingError           // Server returned unexpected JSON shape

    var errorDescription: String? {
        switch self {
        case .invalidToken:
            return "Sign in failed. Please try again."
        case .networkError(let msg):
            return "Network error: \(msg)"
        case .tokenExpired:
            return "Your session has expired. Please sign in again."
        case .noRefreshToken:
            return "No session found. Please sign in again."
        case .serverError(let code):
            return "Server error (\(code)). Please try again."
        case .decodingError:
            return "Unexpected server response. Please try again."
        }
    }
}

// MARK: - Secure Auth Manager

/// Central authentication manager for the Journey app.
/// @MainActor ensures all @Published updates happen on the main thread.
@MainActor
class SecureAuthManager: ObservableObject {

    // MARK: - Published State
    @Published var isAuthenticated = false
    @Published var isRefreshing    = false

    // MARK: - Keychain Keys
    private let accessTokenKey  = "journey_access_token"
    private let refreshTokenKey = "journey_refresh_token"
    private let appleUserIDKey  = "journey_apple_user_id"

    // MARK: - API Configuration
    //
    // Swap this string when the backend URL is confirmed.
    // Nothing else needs to change — all endpoints build from this.
    var baseURL = "http://18.116.67.186"

    var session: URLSession = .shared

    // MARK: - Init
    init() {
        if demoMode {
            // Restore demo session if one was previously established.
            isAuthenticated = UserDefaults.standard.bool(forKey: "demo_session_active")
            return
        }
        restoreSession()
        // Launched in the background before the first unlock, the Keychain is
        // unreadable; restore once it opens instead of staying signed out.
        NotificationCenter.default.addObserver(
            forName: UIApplication.protectedDataDidBecomeAvailableNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.restoreSession() }
        }
    }

    /// A stored refresh token means signed in, before any network call: only the
    /// server rejecting it ends the session (see silentRefresh).
    private func restoreSession() {
        guard !isAuthenticated, readToken(key: refreshTokenKey) != nil else { return }
        // Reinstall: the token survived but the participant hash didn't, and only
        // login() makes it. Sign in again rather than upload as "unidentified".
        guard ParticipantID.isStored else {
            Self.log("Auth: stored session but no participant ID (reinstall), signing out")
            clearTokens()
            return
        }
        isAuthenticated = true
        Task { await silentRefresh() }
    }

    // MARK: - Login (Apple Sign In)
    //
    // Called after a successful Apple Sign In authorization.
    //
    // Parameters:
    //   identityToken — one-time JWT from Apple (credential.identityToken)
    //   fullName      — user's name; only present on very first Apple login.
    //                   Pass nil when empty — backend only needs it once.
    //   appleUserID   — Apple's stable per-user identifier (credential.user)
    //
    // Throws: AuthError
    func login(identityToken: String, fullName: String?, appleUserID: String) async throws {

        // Derive and persist the anonymous participant hash for both demo and
        // real paths — runs before any branch so demo sessions get one too.
        // The patient's name is intentionally never stored or uploaded.
        ParticipantID.store(forAppleUserID: appleUserID)

        // ── DEMO MODE BLOCK — DELETE BEFORE SHIPPING ─────────────
        if demoMode {
            UserDefaults.standard.set(true, forKey: "demo_session_active")
            isAuthenticated = true
            return
        }
       // ── END DEMO MODE BLOCK ──────────────────────────────────────

        guard let url = URL(string: "\(baseURL)/auth/login") else { return }
        var request        = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 15

        // Identity is conveyed solely by the Apple identity token; the
        // patient's name is never transmitted.
        let body: [String: String] = ["identity_token": identityToken]
        request.httpBody = try JSONEncoder().encode(body)

        let (data, response) = try await session.data(for: request)

        guard let http = response as? HTTPURLResponse else {
            throw AuthError.networkError("No response from server.")
        }

        switch http.statusCode {
        case 200:
            guard let tokens = try? JSONDecoder().decode(AuthTokenResponse.self, from: data) else {
                throw AuthError.decodingError
            }
            storeTokens(
                access:  tokens.accessToken,
                refresh: tokens.refreshToken
            )
            isAuthenticated = true

        case 400, 401:
            throw AuthError.invalidToken

        default:
            throw AuthError.serverError(http.statusCode)
        }
    }

    // MARK: - Silent Refresh
    //
    // Exchanges the stored refresh token for a new access token.
    // Called on app launch (init) and on 401 inside authenticatedRequest().
    //
    // 400/401 → the server rejected the refresh token → clear tokens, force login.
    // Offline, timeout, 5xx, unreadable body → keep the session and try again
    // later: logging out on those signed participants out at random, and nobody
    // noticed until they opened the app (no check-ins meanwhile).
    //
    // Note: per the backend spec, only the access token is rotated on refresh.
    // The refresh token stays the same until logout or expiry (365 days).
    //
    // Returns true only when a new access token was stored.
    @discardableResult
    func silentRefresh() async -> Bool {
        guard let refreshToken = readToken(key: refreshTokenKey) else {
            isAuthenticated = false
            return false
        }

        isRefreshing = true
        defer { isRefreshing = false }

        guard let url = URL(string: "\(baseURL)/auth/refresh") else { return false }
        var request        = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 15
        request.httpBody = try? JSONEncoder().encode(["refresh_token": refreshToken])

        let data: Data
        let http: HTTPURLResponse
        do {
            let (body, response) = try await session.data(for: request)
            guard let r = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
            (data, http) = (body, r)
        } catch {
            Self.log("Auth: refresh failed (\(error.localizedDescription)), staying signed in")
            return false
        }

        switch http.statusCode {
        case 200:
            guard let refreshed = try? JSONDecoder().decode(RefreshTokenResponse.self, from: data) else {
                Self.log("Auth: refresh response unreadable, staying signed in")
                return false
            }
            // Only replace the access token — refresh token is unchanged
            KeychainManager.shared.save(key: accessTokenKey, data: Data(refreshed.accessToken.utf8))
            isAuthenticated = true
            return true

        case 400, 401:
            Self.log("Auth: refresh rejected (HTTP \(http.statusCode)), signing out")
            clearTokens()
            isAuthenticated = false
            return false

        default:
            Self.log("Auth: refresh got HTTP \(http.statusCode), staying signed in")
            return false
        }
    }

    private static func log(_ line: String) {
        print(line)
        Logger.shared.append(line)
    }

    // MARK: - Authenticated Request Helper
    //
    // Use this for EVERY API call after login.
    // Attaches the Bearer token and handles 401 → refresh → retry once.
    //
    // On 401 from an API call:
    //   - Decodes the backend error code from the response body
    //   - invalid_grant → session dead, clear tokens, throw immediately
    //   - token_expired / invalid_token → silentRefresh() then retry once
    //   - If refresh also fails → throws tokenExpired
    //
    // Parameters:
    //   endpoint — path after baseURL, e.g. "/api/surveys/pending"
    //   method   — HTTP method, defaults to "GET"
    //   body     — optional dictionary encoded as JSON (for POST/PUT)
    //
    // Returns: raw Data (caller decodes)
    // Throws:  AuthError
    func authenticatedRequest(
        endpoint: String,
        method: String = "GET",
        body: [String: Any]? = nil,
        allowRetry: Bool = true
    ) async throws -> Data {

        // ── DEMO MODE: skip auth, send request without Bearer token ──
        if demoMode {
            guard let url = URL(string: "\(baseURL)\(endpoint)") else {
                throw AuthError.networkError("Invalid URL.")
            }
            var request = URLRequest(url: url)
            request.httpMethod = method
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.timeoutInterval = 15
            if let body {
                request.httpBody = try JSONSerialization.data(withJSONObject: body)
            }
            let (data, _) = try await session.data(for: request)
            return data
        }
        // ── END DEMO MODE ────────────────────────────────────────────────

        guard let accessToken = readToken(key: accessTokenKey) else {
            throw AuthError.tokenExpired
        }
        guard let url = URL(string: "\(baseURL)\(endpoint)") else {
            throw AuthError.networkError("Invalid URL.")
        }

        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("application/json",      forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 15

        if let body {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw AuthError.networkError("No response.")
        }

        switch http.statusCode {
        case 200...299:
            return data

        case 401:
            // Decode the error code from the backend response body
            let errorCode = (try? JSONDecoder().decode(BackendErrorResponse.self, from: data))?.error

            // invalid_grant means the refresh token is also dead —
            // no point attempting refresh, send user straight to login
            if errorCode == "invalid_grant" {
                clearTokens()
                isAuthenticated = false
                throw AuthError.tokenExpired
            }

            // token_expired or invalid_token → refresh, then retry exactly once.
            // A refresh that failed offline keeps the session but can't retry.
            guard allowRetry, await silentRefresh() else { throw AuthError.tokenExpired }
            return try await authenticatedRequest(endpoint: endpoint, method: method, body: body, allowRetry: false)

        default:
            throw AuthError.serverError(http.statusCode)
        }
    }

    // MARK: - Logout
    //
    // Calls POST /auth/logout to invalidate the refresh token server-side,
    // then clears all tokens from Keychain regardless of server response.
    func logout() {
        // ── DEMO MODE: skip network call ─────────────────────────
        if !demoMode {
        // ── END DEMO MODE GUARD ─────────────────────────────────────
            Task {
                guard
                    let refreshToken = readToken(key: refreshTokenKey),
                    let url = URL(string: "\(baseURL)/auth/logout")
                else { return }

                var request        = URLRequest(url: url)
                request.httpMethod = "POST"
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                request.httpBody = try? JSONEncoder().encode(["refresh_token": refreshToken])
                _ = try? await session.data(for: request)
            }
        // ── DEMO MODE closing brace ──────────────────────────────
        }
        // ── END DEMO MODE GUARD ─────────────────────────────────────

        UserDefaults.standard.removeObject(forKey: "demo_session_active")
        clearTokens()
        isAuthenticated = false
    }

    // MARK: - Private Helpers

    private func storeTokens(access: String, refresh: String) {
        KeychainManager.shared.save(key: accessTokenKey,  data: Data(access.utf8))
        KeychainManager.shared.save(key: refreshTokenKey, data: Data(refresh.utf8))
        // NOTE: the raw Apple user ID is intentionally NOT stored — only the
        // one-way ParticipantID hash (UserDefaults) is kept, so the device
        // never holds a raw re-identification key. clearTokens() still deletes
        // appleUserIDKey to purge any value written by earlier builds.
    }

    private func clearTokens() {
        KeychainManager.shared.delete(key: accessTokenKey)
        KeychainManager.shared.delete(key: refreshTokenKey)
        KeychainManager.shared.delete(key: appleUserIDKey)
    }

    private func readToken(key: String) -> String? {
        guard let data = KeychainManager.shared.read(key: key) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
