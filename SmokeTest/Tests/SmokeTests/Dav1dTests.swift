import avif.dav1d
import CSmoke
import Foundation
import Testing

private let expectedDav1d = ProcessInfo.processInfo.environment["DAV1D_VERSION"]

@Test func dav1dReportsThePinnedVersion() {
    let version = String(cString: dav1d_version())
    #expect(!version.isEmpty)
    if let expectedDav1d {
        #expect(version == expectedDav1d)
    }
}

@Test func dav1dTypesAndFunctionsAreReachable() {
    #expect(MemoryLayout<Dav1dPicture>.size > 0)
    #expect(csmoke_parse_invalid_sequence_header() != 0)
}
