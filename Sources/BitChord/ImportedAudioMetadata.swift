import AVFoundation
import ImageIO
import MediaPlayer
import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

struct ImportedAudioMetadata {
    var title: String?
    var artist: String?
    var album: String?
    var artwork: Data?

    static func read(_ asset: AVAsset) async -> Self {
        let items = (try? await asset.load(.commonMetadata)) ?? []
        func string(_ identifier: AVMetadataIdentifier) async -> String? {
            guard let item = AVMetadataItem.metadataItems(from: items, filteredByIdentifier: identifier).first,
                  let value = try? await item.load(.stringValue), !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return value
        }
        var result = ImportedAudioMetadata()
        result.title = await string(.commonIdentifierTitle)
        result.artist = await string(.commonIdentifierArtist)
        result.album = await string(.commonIdentifierAlbumName)
        if let item = AVMetadataItem.metadataItems(from: items, filteredByIdentifier: .commonIdentifierArtwork).first,
           let data = try? await item.load(.dataValue), data.count <= 20 * 1024 * 1024 { result.artwork = data }
        return result
    }
}

/// The system player can request a much larger cover than a catalog row.
enum NowPlayingArtwork {
    static let maximumPixels = 1536

    static func decode(_ data: Data) -> CGImage? {
        guard data.count <= 20 * 1024 * 1024,
              let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maximumPixels,
            kCGImageSourceShouldCacheImmediately: true
        ] as CFDictionary)
    }

    static func remoteImage(_ address: String, http: YouTubeHTTP) async -> CGImage? {
        for candidate in MusicArtworkSource.candidates(address, pixels: maximumPixels) {
            guard !Task.isCancelled, let url = URL(string: candidate) else { return nil }
            do {
                let (data, response) = try await http.send(URLRequest(url: url, timeoutInterval: 12))
                guard !Task.isCancelled else { return nil }
                if response.statusCode == 200, let image = decode(data) { return image }
            } catch {
                if Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled { return nil }
            }
        }
        return nil
    }

    static func mediaItem(_ image: CGImage) -> MPMediaItemArtwork {
        // Use pixel dimensions, independent of the file's DPI or UIImage scale.
        let bounds = CGSize(width: image.width, height: image.height)
        return MPMediaItemArtwork(boundsSize: bounds) { requestedSize in
            let resized = resized(image, to: requestedSize)
            #if os(macOS)
            return NSImage(cgImage: resized, size: CGSize(width: resized.width, height: resized.height))
            #else
            return UIImage(cgImage: resized, scale: 1, orientation: .up)
            #endif
        }
    }

    private static func resized(_ image: CGImage, to size: CGSize) -> CGImage {
        guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else { return image }
        let scale = min(1, size.width / CGFloat(image.width), size.height / CGFloat(image.height))
        let width = max(1, Int((CGFloat(image.width) * scale).rounded()))
        let height = max(1, Int((CGFloat(image.height) * scale).rounded()))
        guard width != image.width || height != image.height else { return image }
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return image }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage() ?? image
    }
}

@MainActor enum LocalArtworkCache {
    #if os(macOS)
    private static let cache = NSCache<NSURL, NSImage>()
    #else
    private static let cache = NSCache<NSURL, UIImage>()
    #endif
    static func image(at url: URL) -> Image? {
        cache.countLimit = 100
        #if os(macOS)
        if let cached = cache.object(forKey: url as NSURL) { return Image(nsImage: cached) }
        guard let loaded = NSImage(contentsOf: url) else { return nil }
        cache.setObject(loaded, forKey: url as NSURL)
        return Image(nsImage: loaded)
        #else
        if let cached = cache.object(forKey: url as NSURL) { return Image(uiImage: cached) }
        guard let loaded = UIImage(contentsOfFile: url.path) else { return nil }
        cache.setObject(loaded, forKey: url as NSURL)
        return Image(uiImage: loaded)
        #endif
    }
}

extension MusicStore {
    func saveArtwork(_ data: Data) throws -> String {
        guard data.count <= 20 * 1024 * 1024 else { throw CocoaError(.fileReadTooLarge) }
        #if os(macOS)
        guard NSImage(data: data) != nil else { throw CocoaError(.fileReadCorruptFile) }
        #else
        guard UIImage(data: data) != nil else { throw CocoaError(.fileReadCorruptFile) }
        #endif
        let relative = "artwork/\(UUID().uuidString).image"
        let url = storage.directory.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
        return relative
    }
}
