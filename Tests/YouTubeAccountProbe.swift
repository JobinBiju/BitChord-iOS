import Foundation

@main struct YouTubeAccountProbe {
    @MainActor static func main() async throws {
        let output = URL(fileURLWithPath: CommandLine.arguments[1])
        try FileManager.default.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
        let results = await YouTubeAccountChecks.run(directory: output.deletingLastPathComponent())
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(results).write(to: output, options: .atomic)
        for result in results { print("\(result.passed ? "PASS" : "FAIL") \(result.step)") }
        exit(results.allSatisfy(\.passed) ? 0 : 1)
    }
}
