import DeappjeCore
import SwiftUI
import UIKit

/// The core's export bundle as a file the share sheet can hand on: the
/// bytes as the core made them, under the name it gave them. What is in
/// the archive is the core's; the shell only puts it where the system can
/// reach it.
public struct ExportedFile: Identifiable, Equatable, Sendable {
    /// Where the archive was written.
    public let url: URL
    /// What the core calls the file.
    public let fileName: String
    /// What kind of file it is (`application/zip`).
    public let mimeType: String
    /// How many groups and objects it holds, as the core counted them.
    public let groups: UInt32
    public let objects: UInt32

    public var id: URL { url }

    /// Writes a bundle into a folder of its own under `directory` (the
    /// temporary directory unless said), so two exports never collide and
    /// the file keeps the core's name.
    public static func write(_ bundle: ExportBundle, in directory: URL = FileManager.default.temporaryDirectory) throws -> ExportedFile {
        let folder = directory.appendingPathComponent("export-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // The name is the core's; only what could leave the folder is taken out.
        let name = bundle.fileName.replacingOccurrences(of: "/", with: "-")
        let url = folder.appendingPathComponent(name.isEmpty ? "deappje-export.zip" : name, isDirectory: false)
        try bundle.bytes.write(to: url, options: [.atomic, .completeFileProtection])
        return ExportedFile(url: url, fileName: bundle.fileName, mimeType: bundle.mimeType, groups: bundle.groups, objects: bundle.objects)
    }

    /// Removes the file and its folder once it was handed on.
    public func remove() {
        try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
    }
}

/// The system's share sheet over a file.
struct ShareSheet: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

/// A button that asks the core for an export and hands the file to the
/// share sheet; the copy on disk is removed when the sheet closes.
struct ExportButton: View {
    let title: String
    let make: () async throws -> ExportBundle
    @State private var exported: ExportedFile?
    @State private var busy = false
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button {
                busy = true
                Task {
                    do {
                        exported = try ExportedFile.write(try await make())
                        problem = nil
                    } catch {
                        problem = ErrorText.describe(error)
                    }
                    busy = false
                }
            } label: {
                Label(busy ? "Making the file" : title, systemImage: "square.and.arrow.up")
            }
            .disabled(busy)
            if let problem {
                Text(problem)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
        .sheet(item: $exported, onDismiss: nil) { file in
            ShareSheet(url: file.url)
                .onDisappear { file.remove() }
        }
    }
}
