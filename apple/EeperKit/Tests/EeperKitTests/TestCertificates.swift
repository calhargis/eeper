// SPDX-License-Identifier: MIT

// Throwaway test certificates, generated once with openssl for these tests only. The
// private keys are not in the repository. "eeper test CA" signed the leaf for eeper.test,
// valid 2026-01-01 to 2026-01-31; the tests evaluate at 2026-01-15. "some other CA" is an
// unrelated CA that must not be accepted.
enum TestCertificates {
    static let eeperCA = """
    -----BEGIN CERTIFICATE-----
    MIIBdDCCARqgAwIBAgIUHYlsINROnxvrFYEPZOfTSLCdDfYwCgYIKoZIzj0EAwIw
    GDEWMBQGA1UEAwwNZWVwZXIgdGVzdCBDQTAeFw0yNTAxMDEwMDAwMDBaFw00NTAx
    MDEwMDAwMDBaMBgxFjAUBgNVBAMMDWVlcGVyIHRlc3QgQ0EwWTATBgcqhkjOPQIB
    BggqhkjOPQMBBwNCAAQQdGte8WIasAN917z2m2J2M98lA54OsSaKHV6ka/yCEoAP
    jvSzOJsAr5/LHU3QvY4lYH9JCx5HwbbZ+V79jua9o0IwQDAdBgNVHQ4EFgQUp7mY
    8fpWGCE1tebNS6QXXuCbMd8wDwYDVR0TAQH/BAUwAwEB/zAOBgNVHQ8BAf8EBAMC
    AQYwCgYIKoZIzj0EAwIDSAAwRQIgTBM1oF4hwYt+9NjnFUxgq7Yz73yhbtd4uV3K
    ynYVmxkCIQDEd7hWQls2l8RYd1bHdsy1ZKx4Z7R2pqq56eGj4SfQoQ==
    -----END CERTIFICATE-----
    """

    static let otherCA = """
    -----BEGIN CERTIFICATE-----
    MIIBdTCCARqgAwIBAgIUel92kwh2sVeC6pGdLSOh6yf7dqwwCgYIKoZIzj0EAwIw
    GDEWMBQGA1UEAwwNc29tZSBvdGhlciBDQTAeFw0yNTAxMDEwMDAwMDBaFw00NTAx
    MDEwMDAwMDBaMBgxFjAUBgNVBAMMDXNvbWUgb3RoZXIgQ0EwWTATBgcqhkjOPQIB
    BggqhkjOPQMBBwNCAASAdKYnTU4OXLWViHhQerQHk0ZAQs4/1H80DLLfyRtfi/WL
    EWz9sNaxEYqxvagNWJx2BX5yWDIllVTWwDFqJvwHo0IwQDAdBgNVHQ4EFgQURMRD
    OFyYwF7D9gB0qKqfk5qf5pgwDwYDVR0TAQH/BAUwAwEB/zAOBgNVHQ8BAf8EBAMC
    AQYwCgYIKoZIzj0EAwIDSQAwRgIhAPUDGK/qwT09D6IqgaI65FlBs24US/HctP0K
    ubMkNW9LAiEAtpom5mKersAxbCB/J1a9y2JnfHFXmpdP9Gde/Sn7j3Q=
    -----END CERTIFICATE-----
    """

    static let leaf = """
    -----BEGIN CERTIFICATE-----
    MIIBejCCASGgAwIBAgIUIOSK7V9vpZMIWwrZcVwh7eQcm/owCgYIKoZIzj0EAwIw
    GDEWMBQGA1UEAwwNZWVwZXIgdGVzdCBDQTAeFw0yNjAxMDEwMDAwMDBaFw0yNjAx
    MzEwMDAwMDBaMBUxEzARBgNVBAMMCmVlcGVyLnRlc3QwWTATBgcqhkjOPQIBBggq
    hkjOPQMBBwNCAAT1znbL1VvvxpXB0TuHptbJyMBRSfvGPwo7gZX0TAvnchN2Bpzz
    M5NcnA0OtyJtTmM1CJwqDwNaP1O4eeMWpR05o0wwSjAVBgNVHREEDjAMggplZXBl
    ci50ZXN0MBMGA1UdJQQMMAoGCCsGAQUFBwMBMA4GA1UdDwEB/wQEAwIHgDAMBgNV
    HRMBAf8EAjAAMAoGCCqGSM49BAMCA0cAMEQCIDWcJMvRP743H5MFBlu146u3XfqJ
    d8Cr85pGO0Y9VsUSAiACArtPpT3Jx+Kbsdapki+paRzfzJCIR/2EzJCAUJ2b8w==
    -----END CERTIFICATE-----
    """
}
