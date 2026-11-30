import AppKit
import ImageIO
import UniformTypeIdentifiers

enum ScreenshotFailure: LocalizedError {
    case noDisplay, capture, encode, pasteboard

    var errorDescription: String? {
        switch self {
        case .noDisplay: return "Не удалось найти экран для съёмки."
        case .capture: return "Не удалось получить изображение экрана. Проверьте разрешение в настройках macOS."
        case .encode: return "Не удалось подготовить изображение PNG."
        case .pasteboard: return "Не удалось записать изображение в буфер обмена."
        }
    }
}

enum ScreenshotFiles {
    static func png(_ image: CGImage) throws -> Data {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
            throw ScreenshotFailure.encode
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw ScreenshotFailure.encode }
        return data as Data
    }

    @MainActor
    static func copy(_ image: CGImage) throws {
        let item = NSPasteboardItem()
        guard item.setData(try png(image), forType: .png) else { throw ScreenshotFailure.pasteboard }
        let board = NSPasteboard.general
        board.clearContents()
        guard board.writeObjects([item]) else { throw ScreenshotFailure.pasteboard }
    }

    static func saveToDesktop(_ image: CGImage, created: Date) throws -> URL {
        let desktop = try FileManager.default.url(for: .desktopDirectory, in: .userDomainMask,
                                                  appropriateFor: nil, create: false)
        let folder = desktop.appending(path: "screenshots", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let stamp = created.formatted(.iso8601.year().month().day().time(includingFractionalSeconds: false)
            .timeSeparator(.omitted))
        let name = "Screenshot \(stamp)-\(UUID().uuidString.prefix(6)).png"
        let path = folder.appending(path: name)
        try png(image).write(to: path, options: .atomic)
        return path
    }

    static func crop(_ image: CGImage, selection: CGRect, displaySize: CGSize) -> CGImage? {
        guard displaySize.width > 0, displaySize.height > 0 else { return nil }
        let horizontal = CGFloat(image.width) / displaySize.width
        let vertical = CGFloat(image.height) / displaySize.height
        let source = CGRect(x: selection.minX * horizontal, y: selection.minY * vertical,
                            width: selection.width * horizontal, height: selection.height * vertical)
            .integral.intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard !source.isEmpty else { return nil }
        return image.cropping(to: source)
    }
}
