// SPDX-License-Identifier: MIT

@testable import EeperKit
import Security
import XCTest

/// Pinning: trust a certificate only when it chains to eeper's own CA and names the host.
final class PinnedTrustTests: XCTestCase {
    private let duringValidity = Date(timeIntervalSince1970: 1_768_478_400) // 2026-01-15

    private func trust(for pem: String) throws -> SecTrust {
        let leaf = try XCTUnwrap(PinnedTrust.certificates(pem: pem).first)
        var trust: SecTrust?
        XCTAssertEqual(SecTrustCreateWithCertificates(leaf, SecPolicyCreateBasicX509(), &trust), errSecSuccess)
        return try XCTUnwrap(trust)
    }

    func testReadsPEM() {
        XCTAssertEqual(PinnedTrust.certificates(pem: TestCertificates.eeperCA).count, 1)
        XCTAssertEqual(PinnedTrust.certificates(pem: TestCertificates.eeperCA + "\n" + TestCertificates.otherCA).count, 2)
        XCTAssertEqual(PinnedTrust.certificates(pem: "not a certificate").count, 0)
    }

    func testAcceptsTheEeperCAForTheRightHost() throws {
        let anchors = PinnedTrust.certificates(pem: TestCertificates.eeperCA)
        XCTAssertTrue(PinnedTrust.evaluate(try trust(for: TestCertificates.leaf), host: "eeper.test", anchors: anchors, at: duringValidity))
    }

    func testRefusesAnotherHost() throws {
        let anchors = PinnedTrust.certificates(pem: TestCertificates.eeperCA)
        XCTAssertFalse(PinnedTrust.evaluate(try trust(for: TestCertificates.leaf), host: "evil.test", anchors: anchors, at: duringValidity))
    }

    func testRefusesAnotherCA() throws {
        let anchors = PinnedTrust.certificates(pem: TestCertificates.otherCA)
        XCTAssertFalse(PinnedTrust.evaluate(try trust(for: TestCertificates.leaf), host: "eeper.test", anchors: anchors, at: duringValidity))
    }

    func testRefusesAnExpiredCertificate() throws {
        let anchors = PinnedTrust.certificates(pem: TestCertificates.eeperCA)
        let afterExpiry = Date(timeIntervalSince1970: 1_771_000_000) // 2026-02-13
        XCTAssertFalse(PinnedTrust.evaluate(try trust(for: TestCertificates.leaf), host: "eeper.test", anchors: anchors, at: afterExpiry))
    }

    func testRefusesWithoutAnyAnchor() throws {
        XCTAssertFalse(PinnedTrust.evaluate(try trust(for: TestCertificates.leaf), host: "eeper.test", anchors: [], at: duringValidity))
    }
}
