import avif
import CSmoke
import Foundation
import Testing

// `sh build.sh test` passes the versions pinned in build.sh. Without them
// (a bare `swift test`) the version checks only require a non-empty string.
private let expectedLibavif = ProcessInfo.processInfo.environment["LIBAVIF_VERSION"]

@Test func libavifReportsThePinnedVersion() {
    let version = String(cString: avifVersion())
    #expect(!version.isEmpty)
    if let expectedLibavif {
        #expect(version == expectedLibavif)
    }
}

@Test func dav1dIsTheOnlyCodec() {
    var buffer = [CChar](repeating: 0, count: 256)
    avifCodecVersions(&buffer)
    #expect(String(cString: buffer).hasPrefix("dav1d [dec]:"))
}

@Test func decodesTenBitFixture() throws {
    let url = try #require(Bundle.module.url(forResource: "Gradient10", withExtension: "avif", subdirectory: "Fixtures"))
    let data = try Data(contentsOf: url)
    var width: UInt32 = 0, height: UInt32 = 0, depth: UInt32 = 0
    let result = data.withUnsafeBytes { bytes in
        csmoke_decode(bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count, &width, &height, &depth)
    }
    #expect(result == 0)
    #expect(width == 256)
    #expect(height == 64)
    #expect(depth == 10)
}

@Test func rejectsDataThatIsNotAVIF() {
    let junk = [UInt8](repeating: 0, count: 64)
    var width: UInt32 = 0, height: UInt32 = 0, depth: UInt32 = 0
    #expect(csmoke_decode(junk, junk.count, &width, &height, &depth) != 0)
}
