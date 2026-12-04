import XCTest
@testable import Susurro

class ScratchHomeTestCase: XCTestCase {
    private struct ScratchHomeIgnored: Error {}

    private var home: URL!
    private var realHome: String?

    override func setUpWithError() throws {
        try super.setUpWithError()
        realHome = ProcessInfo.processInfo.environment["HOME"]
        home = FileManager.default.temporaryDirectory
            .appendingPathComponent("susurro-tests-\(UUID().uuidString)", isDirectory: true)
        setenv("HOME", home.path, 1)
        guard Config.configURL.path.hasPrefix(home.path) else { throw ScratchHomeIgnored() }
    }

    override func tearDownWithError() throws {
        if let realHome { setenv("HOME", realHome, 1) }
        try? FileManager.default.removeItem(at: home)
        try super.tearDownWithError()
    }
}
