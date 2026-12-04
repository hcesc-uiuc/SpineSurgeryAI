//
//  KeychainManagerTests.swift
//  SensingAppTests
//
//  A token save that silently fails keeps the old token, which later fails
//  refresh and logs the participant out.
//

import Foundation
import Security
import XCTest
@testable import SensingApp

final class KeychainManagerTests: XCTestCase {

    private let key = "test_keychain_\(UUID().uuidString)"

    override func tearDown() {
        KeychainManager.shared.delete(key: key)
    }

    private func readString() -> String? {
        KeychainManager.shared.read(key: key).flatMap { String(data: $0, encoding: .utf8) }
    }

    func testSaveReplacesAnExistingValue() {
        KeychainManager.shared.save(key: key, data: Data("old".utf8))
        KeychainManager.shared.save(key: key, data: Data("new".utf8))
        XCTAssertEqual(readString(), "new", "a second save must replace the first (e.g. a new refresh token)")
    }

    /// Items written by an older build may carry a different accessibility class.
    func testSaveReplacesAnItemWithADifferentAccessibility() {
        let legacy: [CFString: Any] = [
            kSecClass:          kSecClassGenericPassword,
            kSecAttrAccount:    key,
            kSecValueData:      Data("old".utf8),
            kSecAttrAccessible: kSecAttrAccessibleWhenUnlocked,
        ]
        XCTAssertEqual(SecItemAdd(legacy as CFDictionary, nil), errSecSuccess)
        KeychainManager.shared.save(key: key, data: Data("new".utf8))
        XCTAssertEqual(readString(), "new", "save left the older item in place")
    }

    func testDeleteRemovesTheValue() {
        KeychainManager.shared.save(key: key, data: Data("x".utf8))
        KeychainManager.shared.delete(key: key)
        XCTAssertNil(readString())
    }
}
