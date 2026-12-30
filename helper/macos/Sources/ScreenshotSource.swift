import Cocoa
import ImageIO

/// One screenshot prepared for a vision request and kept only in memory.
struct ScreenshotImage {
    let data: Data
    let mediaType: String
    let name: String
    let width: Int
    let height: Int
    let sourceLabel: String

    /// Small thumbnail for the transcript; never retain a full-resolution
    /// decoded image just to show a ~240pt preview.
    func previewThumbnail(maxPixelSize: CGFloat = 480) -> NSImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        return NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
    }
}

enum ScreenshotReadFailure: Error {
    case notFound
    case unreadable
    case tooLarge
}

/// Read-only access to the most recent screenshot. The clipboard is checked
/// first (macOS "Save to Clipboard" / Ctrl+Cmd+Shift+3/4); otherwise the newest
/// screenshot-named image in the configured save directory or Desktop is used.
/// No clipboard content is modified and no process/system setting is touched.
enum ScreenshotReader {
    private static let maxDimension: CGFloat = 2400
    private static let maxBytes = 8 * 1024 * 1024

    static func latest() -> Result<ScreenshotImage, ScreenshotReadFailure> {
        if let image = pasteboardImages(allowFiles: false).first { return .success(image) }
        if let image = readLatestScreenshotFile() { return .success(image) }
        return .failure(.notFound)
    }

    /// Images currently on the pasteboard. Used both for "latest screenshot"
    /// (allowFiles: false) and for pasting images into the dialog.
    static func pasteboardImages(
        from pasteboard: NSPasteboard = .general,
        allowFiles: Bool = true
    ) -> [ScreenshotImage] {
        var images: [ScreenshotImage] = []
        if let items = pasteboard.pasteboardItems {
            for (index, item) in items.enumerated() {
                guard images.count < 4 else { break }
                var data: Data?
                if let png = item.data(forType: .png) {
                    data = png
                } else if let tiff = item.data(forType: .tiff) {
                    data = tiff
                }
                guard let data else { continue }
                let name = "pasted-image-\(index + 1).png"
                if let image = normalize(data: data, name: name, source: "pasteboard") {
                    images.append(image)
                }
            }
        }
        if images.isEmpty, allowFiles,
           let urls = pasteboard.readObjects(
               forClasses: [NSURL.self],
               options: [.urlReadingFileURLsOnly: true]
           ) as? [URL] {
            let extensions: Set<String> = ["png", "jpg", "jpeg", "heic", "webp", "tif", "tiff"]
            for url in urls {
                guard images.count < 4, extensions.contains(url.pathExtension.lowercased()) else { continue }
                guard let data = try? Data(contentsOf: url) else { continue }
                if let image = normalize(data: data, name: url.lastPathComponent, source: "pasteboard") {
                    images.append(image)
                }
            }
        }
        return images
    }

    private static func readLatestScreenshotFile() -> ScreenshotImage? {
        let fileManager = FileManager.default
        var candidates: [(url: URL, modified: Date)] = []
        let patterns = [
            "screenshot", "screen shot", "截屏", "屏幕截图", "截圖",
            "captura de pantalla", "capture d'écran", "capture d’ecran",
            "bildschirmfoto", "スクリーンショット", "skärmavbild", "schermata", "снимок экрана",
        ]
        let extensions: Set<String> = ["png", "jpg", "jpeg", "heic", "tif", "tiff"]

        for directory in screenshotDirectories() {
            guard let urls = try? fileManager.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey],
                options: [.skipsHiddenFiles]
            ) else { continue }
            for url in urls {
                let ext = url.pathExtension.lowercased()
                guard extensions.contains(ext) else { continue }
                let name = url.lastPathComponent.lowercased()
                guard patterns.contains(where: { name.contains($0) }) else { continue }
                let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey])
                guard values?.isRegularFile == true else { continue }
                candidates.append((url, values?.contentModificationDate ?? .distantPast))
            }
        }
        guard let newest = candidates.max(by: { $0.modified < $1.modified }) else { return nil }
        guard let data = try? Data(contentsOf: newest.url) else { return nil }
        return normalize(data: data, name: newest.url.lastPathComponent, source: newest.url.lastPathComponent)
    }

    private static func screenshotDirectories() -> [URL] {
        var directories: [URL] = []
        let defaults = UserDefaults(suiteName: "com.apple.screencapture")
        for key in ["location", "location-last"] {
            guard let raw = defaults?.string(forKey: key), !raw.isEmpty else { continue }
            let expanded = (raw as NSString).expandingTildeInPath
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: expanded, isDirectory: &isDirectory),
                  isDirectory.boolValue else { continue }
            let url = URL(fileURLWithPath: expanded, isDirectory: true)
            if !directories.contains(url) { directories.append(url) }
        }
        let desktop = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Desktop", isDirectory: true)
        if !directories.contains(desktop) { directories.append(desktop) }
        return directories
    }

    private static func normalize(data: Data, name: String, source: String) -> ScreenshotImage? {
        guard let rep = bitmap(from: data) else { return nil }
        let width = rep.pixelsWide
        let height = rep.pixelsHigh
        guard width > 0, height > 0 else { return nil }

        let finalRep: NSBitmapImageRep
        let longest = CGFloat(max(width, height))
        if longest > maxDimension, let cgImage = rep.cgImage {
            let scale = maxDimension / longest
            let newWidth = max(1, Int((CGFloat(width) * scale).rounded()))
            let newHeight = max(1, Int((CGFloat(height) * scale).rounded()))
            let colorSpace = CGColorSpaceCreateDeviceRGB()
            guard let context = CGContext(
                data: nil,
                width: newWidth,
                height: newHeight,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return nil }
            context.interpolationQuality = .high
            context.draw(cgImage, in: CGRect(x: 0, y: 0, width: newWidth, height: newHeight))
            guard let resized = context.makeImage() else { return nil }
            finalRep = NSBitmapImageRep(cgImage: resized)
        } else {
            finalRep = rep
        }

        var outputName = name
        if !outputName.lowercased().hasSuffix(".png") {
            outputName = (outputName as NSString).deletingPathExtension + ".png"
        }
        guard var encoded = finalRep.representation(using: .png, properties: [:]) else { return nil }
        var mediaType = "image/png"
        if encoded.count > maxBytes,
           let jpeg = finalRep.representation(using: .jpeg, properties: [.compressionFactor: 0.85]) {
            encoded = jpeg
            mediaType = "image/jpeg"
            outputName = (outputName as NSString).deletingPathExtension + ".jpg"
        }
        guard encoded.count <= maxBytes else { return nil }
        return ScreenshotImage(
            data: encoded,
            mediaType: mediaType,
            name: outputName,
            width: finalRep.pixelsWide,
            height: finalRep.pixelsHigh,
            sourceLabel: source
        )
    }

    private static func bitmap(from data: Data) -> NSBitmapImageRep? {
        if let rep = NSBitmapImageRep(data: data) { return rep }
        guard let image = NSImage(data: data),
              let tiff = image.tiffRepresentation else { return nil }
        return NSBitmapImageRep(data: tiff)
    }
}
