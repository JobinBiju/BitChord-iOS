import Foundation

@main struct CatalogProbe {
    static func main() async {
        do {
            let songs = try await YouTubeCatalog().search("piano")
            print("Live guest catalog: \(songs.count) parsed tracks")
            if songs.isEmpty { exit(1) }
        } catch {
            fputs("Live guest catalog failed: \(error.localizedDescription)\n", stderr)
            exit(1)
        }
    }
}
