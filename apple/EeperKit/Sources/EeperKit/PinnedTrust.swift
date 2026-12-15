// SPDX-License-Identifier: MIT

import Foundation
import Security

/// Trusts one thing only: server certificates that chain to this eeper install's own local
/// certificate authority (the Caddy root), for the host being connected to.
///
/// eeper signs its HTTPS certificates with a CA it creates at install time. Phones and Macs
/// trust it because the user installed it. An Apple TV has no easy way to do that, so the app
/// carries the CA itself and checks against it here. The system's public CAs are
/// deliberately NOT accepted as well: a certificate from anywhere else is refused.
public final class PinnedTrust: NSObject, URLSessionDelegate, @unchecked Sendable {
    private let anchors: [SecCertificate]

    public init(anchors: [SecCertificate]) {
        self.anchors = anchors
    }

    public func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = challenge.protectionSpace.serverTrust
        else {
            completionHandler(.performDefaultHandling, nil)
            return
        }
        if Self.evaluate(trust, host: challenge.protectionSpace.host, anchors: anchors) {
            completionHandler(.useCredential, URLCredential(trust: trust))
        } else {
            completionHandler(.cancelAuthenticationChallenge, nil)
        }
    }

    /// True when `trust` chains to one of `anchors` and its certificate is valid for `host`.
    /// `date` replaces "now" in tests, so fixed test certificates keep working.
    static func evaluate(_ trust: SecTrust, host: String, anchors: [SecCertificate], at date: Date? = nil) -> Bool {
        guard !anchors.isEmpty else { return false }
        SecTrustSetPolicies(trust, SecPolicyCreateSSL(true, host as CFString))
        SecTrustSetAnchorCertificates(trust, anchors as CFArray)
        SecTrustSetAnchorCertificatesOnly(trust, true)
        if let date { SecTrustSetVerifyDate(trust, date as CFDate) }
        return SecTrustEvaluateWithError(trust, nil)
    }

    /// The certificates in PEM text: one or more `BEGIN CERTIFICATE` blocks. Anything that
    /// does not decode is skipped, so an empty result means "no usable certificate".
    public static func certificates(pem: String) -> [SecCertificate] {
        var found: [SecCertificate] = []
        for block in pem.components(separatedBy: "-----BEGIN CERTIFICATE-----").dropFirst() {
            guard let end = block.range(of: "-----END CERTIFICATE-----") else { continue }
            let base64 = block[..<end.lowerBound]
                .components(separatedBy: .whitespacesAndNewlines)
                .joined()
            if let der = Data(base64Encoded: base64),
               let certificate = SecCertificateCreateWithData(nil, der as CFData)
            {
                found.append(certificate)
            }
        }
        return found
    }
}
