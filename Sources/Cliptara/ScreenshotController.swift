import AppKit
import Foundation
import ImageIO

enum ScreenshotCaptureResult {
    case captured(ScreenshotImage)
    case cancelled
}

struct ScreenshotImage {
    let image: CGImage
    let baseName: String
    let directory: URL
}

enum ScreenshotControllerError: LocalizedError {
    case captureFailed(String)
    case unreadableImage
    case copyFailed

    var errorDescription: String? {
        switch self {
        case .captureFailed(let message):
            return message
        case .unreadableImage:
            return Localizer.text("Не удалось открыть снимок.", "Could not read the screenshot.")
        case .copyFailed:
            return Localizer.text("Не удалось скопировать снимок.", "Could not copy the screenshot.")
        }
    }
}

final class ScreenshotController: @unchecked Sendable {
    private let queue = DispatchQueue(label: "cliptara.screenshot.queue", qos: .userInitiated)

    func captureSelectedArea(
        action: ScreenshotAction,
        format: ScreenshotFileFormat,
        muteSound: Bool,
        directory: URL
    ) async throws -> ScreenshotCaptureResult {
        try await capture(
            action: action,
            format: format,
            interactive: true,
            muteSound: muteSound,
            directory: directory,
            failure: Localizer.text("Не удалось сделать скриншот области.", "Could not capture selected area screenshot.")
        )
    }

    func captureFullScreen(
        action: ScreenshotAction,
        format: ScreenshotFileFormat,
        muteSound: Bool,
        directory: URL
    ) async throws -> ScreenshotCaptureResult {
        try await capture(
            action: action,
            format: format,
            interactive: false,
            muteSound: muteSound,
            directory: directory,
            failure: Localizer.text("Не удалось сделать скриншот экрана.", "Could not capture full-screen screenshot.")
        )
    }

    func captureWindow(
        windowID: CGWindowID,
        action: ScreenshotAction,
        format: ScreenshotFileFormat,
        muteSound: Bool,
        directory: URL
    ) async throws -> ScreenshotCaptureResult {
        try await capture(
            action: action,
            format: format,
            interactive: false,
            additionalArguments: ["-l", String(windowID)],
            muteSound: muteSound,
            directory: directory,
            failure: Localizer.text("Не удалось сделать скриншот выбранного окна.", "Could not capture selected window.")
        )
    }

    @MainActor
    private func capture(
        action: ScreenshotAction,
        format: ScreenshotFileFormat,
        interactive: Bool,
        additionalArguments: [String] = [],
        muteSound: Bool,
        directory: URL,
        failure: String
    ) async throws -> ScreenshotCaptureResult {
        let files = FileManager.default
        let temp = files.temporaryDirectory.appendingPathComponent("cliptara-shot-\(UUID().uuidString)", isDirectory: true)
        try files.createDirectory(at: temp, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: temp) }

        let outputFormat: ScreenshotFileFormat = action == .copyToClipboard ? .png : format
        let output = temp.appendingPathComponent("capture").appendingPathExtension(outputFormat.fileExtension)
        var arguments: [String] = []
        if muteSound { arguments.append("-x") }
        if interactive { arguments.append("-i") }
        arguments += additionalArguments + ["-t", outputFormat.screencaptureFormat, output.path]

        let result = try await runScreencapture(arguments: arguments)
        let stderr = result.stderr.lowercased()
        if interactive, stderr.contains("cancel") || stderr.contains("could not create image from rect")
            || (result.status == 0 && !files.fileExists(atPath: output.path)) {
            return .cancelled
        }
        guard result.status == 0 else {
            throw ScreenshotControllerError.captureFailed(result.stderr.isEmpty ? failure : result.stderr)
        }

        let data = try Data(contentsOf: output)
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else {
            throw ScreenshotControllerError.unreadableImage
        }
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd_HH-mm-ss"
        var baseName = "Screenshot_\(formatter.string(from: Date()))"

        if action != .copyToClipboard {
            try files.createDirectory(at: directory, withIntermediateDirectories: true)
            let url = try Self.saveNewFile(data, basename: baseName, extension: format.fileExtension, in: directory)
            baseName = url.deletingPathExtension().lastPathComponent
        }
        if action != .saveToFiles {
            let clipboardImage = NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            guard pasteboard.writeObjects([clipboardImage]) else { throw ScreenshotControllerError.copyFailed }
        }

        return .captured(ScreenshotImage(image: image, baseName: baseName, directory: directory))
    }

    static func saveNewFile(_ data: Data, basename: String, extension fileExtension: String, in directory: URL) throws -> URL {
        var index = 0
        while true {
            let name = index == 0 ? basename : "\(basename)_\(index + 1)"
            let url = directory.appendingPathComponent(name).appendingPathExtension(fileExtension)
            do {
                try data.write(to: url, options: .withoutOverwriting)
                return url
            } catch let error as CocoaError where error.code == .fileWriteFileExists {
                index += 1
            }
        }
    }

    private func runScreencapture(arguments: [String]) async throws -> (status: Int32, stderr: String) {
        try await withCheckedThrowingContinuation { continuation in
            queue.async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
                process.arguments = arguments

                let stderrPipe = Pipe()
                process.standardError = stderrPipe

                do {
                    try process.run()
                    process.waitUntilExit()

                    let data = stderrPipe.fileHandleForReading.readDataToEndOfFile()
                    let stderr = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

                    continuation.resume(returning: (process.terminationStatus, stderr))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

}
