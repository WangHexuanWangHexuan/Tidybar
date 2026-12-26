import XCTest
@testable import TidybarCore

final class JournalTests: XCTestCase {
    func testAjoute_etNeGardeQueLaFin() throws {
        let j = Journal(url: FileManager.default.temporaryDirectory.appendingPathComponent("tidybar-\(UUID().uuidString).log"))
        defer { try? FileManager.default.removeItem(at: j.url) }
        func lines() throws -> [Substring] { try String(contentsOf: j.url, encoding: .utf8).split(separator: "\n") }
        j.note("ignoré : le fichier n'existe pas encore")
        j.trim(); j.note("un"); j.note("deux"); j.note("trois")
        XCTAssertEqual(try lines().count, 3)
        XCTAssertNotNil(try lines()[0].range(of: #"^\d\d:\d\d:\d\d\.\d{3} un$"#, options: .regularExpression))   // à la milliseconde
        j.trim(keeping: 2); j.note("quatre")
        XCTAssertEqual(try lines().map { $0.split(separator: " ").last }, ["deux", "trois", "quatre"])
    }
}
