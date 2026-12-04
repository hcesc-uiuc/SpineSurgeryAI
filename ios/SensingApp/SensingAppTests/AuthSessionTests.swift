//
//  AuthSessionTests.swift
//  SensingAppTests
//
//  Random logouts: a session must only end when the server says it is dead,
//  never because the phone was offline or the server had a bad moment.
//  (Requires demoMode = false.)
//

import Foundation
import XCTest
@testable import SensingApp

/// Answers every request with `result`: a status code, or a network error.
final class AuthStubProtocol: URLProtocol {
    nonisolated(unsafe) static var result: Result<Int, URLError> = .success(200)
    nonisolated(unsafe) static var body: [String: Any] = ["access_token": "fresh_access"]
    nonisolated(unsafe) static var requestCount = 0
    /// Per-path override: (status, body).
    nonisolated(unsafe) static var byPath: [String: (Int, [String: Any])] = [:]

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        Self.requestCount += 1
        if let (status, body) = Self.byPath[request.url!.path] {
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: (try? JSONSerialization.data(withJSONObject: body)) ?? Data())
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        switch Self.result {
        case .failure(let error):
            client?.urlProtocol(self, didFailWithError: error)
        case .success(let status):
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: (try? JSONSerialization.data(withJSONObject: Self.body)) ?? Data())
            client?.urlProtocolDidFinishLoading(self)
        }
    }
}

@MainActor
final class AuthSessionTests: XCTestCase {

    private let refreshKey = "journey_refresh_token"
    private let accessKey  = "journey_access_token"
    private var session: URLSession!
    private let participantKey = "journey_participant_id"
    private var savedParticipant: String?

    override func setUp() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [AuthStubProtocol.self]
        session = URLSession(configuration: config)
        AuthStubProtocol.result = .success(200)
        AuthStubProtocol.body = ["access_token": "fresh_access"]
        AuthStubProtocol.requestCount = 0
        AuthStubProtocol.byPath = [:]
        savedParticipant = UserDefaults.standard.string(forKey: participantKey)
        UserDefaults.standard.set("test_participant_hash", forKey: participantKey)
        KeychainManager.shared.save(key: refreshKey, data: Data("stored_refresh".utf8))
        KeychainManager.shared.save(key: accessKey, data: Data("old_access".utf8))
    }

    override func tearDown() async throws {
        KeychainManager.shared.delete(key: refreshKey)
        KeychainManager.shared.delete(key: accessKey)
        UserDefaults.standard.set(savedParticipant, forKey: participantKey)
    }

    /// Built with no stored token, so its launch refresh doesn't run and skew request counts.
    private func signedInManager() -> SecureAuthManager {
        let stored = KeychainManager.shared.read(key: refreshKey)
        KeychainManager.shared.delete(key: refreshKey)
        let m = SecureAuthManager()
        if let stored { KeychainManager.shared.save(key: refreshKey, data: stored) }
        m.session = session
        m.baseURL = "https://stub.invalid"
        m.isAuthenticated = true
        return m
    }

    private var refreshTokenStillStored: Bool { KeychainManager.shared.read(key: refreshKey) != nil }

    // MARK: launch

    func testLaunchWithAStoredSessionIsSignedInImmediately() {
        // Before: isAuthenticated stayed false until a network round-trip finished,
        // so every launch showed the login screen first (15 s on a bad network).
        let m = SecureAuthManager()
        // Its launch refresh runs after this synchronous code: keep it on the stub.
        m.session = session
        m.baseURL = "https://stub.invalid"
        XCTAssertTrue(m.isAuthenticated, "a stored refresh token means signed in, before any network call")
    }

    func testReinstallWithoutParticipantIDSignsOut() async {   // async: a sync test that frees the manager trips a Swift runtime abort
        // The Keychain outlives an uninstall; UserDefaults (the participant hash) doesn't.
        UserDefaults.standard.removeObject(forKey: participantKey)
        let m = SecureAuthManager()
        XCTAssertFalse(m.isAuthenticated, "must sign in again so login() re-mints the hash")
        XCTAssertFalse(refreshTokenStillStored)
        XCTAssertEqual(AuthStubProtocol.requestCount, 0)
    }

    // MARK: refresh failures that must NOT log out

    func testOfflineRefreshKeepsTheSession() async {
        AuthStubProtocol.result = .failure(URLError(.notConnectedToInternet))
        let m = signedInManager()
        await m.silentRefresh()
        XCTAssertTrue(refreshTokenStillStored, "offline launch deleted the 365-day refresh token")
        XCTAssertTrue(m.isAuthenticated, "offline launch logged the participant out")
    }

    func testTimeoutKeepsTheSession() async {
        AuthStubProtocol.result = .failure(URLError(.timedOut))
        let m = signedInManager()
        await m.silentRefresh()
        XCTAssertTrue(refreshTokenStillStored)
        XCTAssertTrue(m.isAuthenticated)
    }

    func testServerErrorKeepsTheSession() async {
        for status in [500, 502, 503] {
            AuthStubProtocol.result = .success(status)
            let m = signedInManager()
            await m.silentRefresh()
            XCTAssertTrue(refreshTokenStillStored, "HTTP \(status) deleted the refresh token")
            XCTAssertTrue(m.isAuthenticated, "HTTP \(status) logged the participant out")
        }
    }

    // MARK: the server saying the session is dead DOES log out

    func testRejectedRefreshLogsOut() async {
        for status in [400, 401] {
            KeychainManager.shared.save(key: refreshKey, data: Data("stored_refresh".utf8))
            AuthStubProtocol.result = .success(status)
            AuthStubProtocol.body = ["error": "invalid_grant"]
            let m = signedInManager()
            await m.silentRefresh()
            XCTAssertFalse(refreshTokenStillStored, "HTTP \(status): dead session must be cleared")
            XCTAssertFalse(m.isAuthenticated)
        }
    }

    func testSuccessfulRefreshStoresTheNewAccessToken() async {
        let m = signedInManager()
        await m.silentRefresh()
        let access = KeychainManager.shared.read(key: accessKey).flatMap { String(data: $0, encoding: .utf8) }
        XCTAssertEqual(access, "fresh_access")
        XCTAssertTrue(m.isAuthenticated)
    }

    // MARK: API calls

    /// Refresh works but the API still says 401: retry once, then stop (it recursed forever).
    func testRepeated401RetriesOnlyOnce() async {
        AuthStubProtocol.byPath = [
            "/api/surveys":  (401, ["error": "token_expired"]),
            "/auth/refresh": (200, ["access_token": "fresh_access"]),
        ]
        let m = signedInManager()
        do {
            _ = try await m.authenticatedRequest(endpoint: "/api/surveys")
            XCTFail("expected tokenExpired")
        } catch {}
        XCTAssertEqual(AuthStubProtocol.requestCount, 3, "api → refresh → api retry, then stop")
        XCTAssertTrue(m.isAuthenticated, "a refresh the server accepted must not sign out")
    }

    func testApiCallWhileOfflineThrowsButKeepsTheSession() async {
        AuthStubProtocol.result = .failure(URLError(.networkConnectionLost))
        let m = signedInManager()
        do {
            _ = try await m.authenticatedRequest(endpoint: "/api/surveys")
            XCTFail("expected a network error")
        } catch {}
        XCTAssertTrue(refreshTokenStillStored)
        XCTAssertTrue(m.isAuthenticated)
    }
}
