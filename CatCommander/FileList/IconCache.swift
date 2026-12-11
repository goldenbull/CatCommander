import AppKit
import CatCore
import UniformTypeIdentifiers

/// File icons for list rows. Plain files share one icon per extension (cheap, synchronous);
/// folders and packages may carry their own icon (Desktop, apps), so those load per path in the
/// background and the row is redrawn once the real icon arrives.
@MainActor
final class IconCache {
    static let shared = IconCache()

    private var byType: [String: NSImage] = [:]
    private let byPath = NSCache<NSString, NSImage>()
    private var loading: Set<String> = []

    private init() {
        byPath.countLimit = 4000
    }

    func icon(for entry: ListingEntry, loaded: @escaping @MainActor () -> Void) -> NSImage {
        let item = entry.item
        let generic = genericIcon(for: item)
        guard item.isDirectoryLike || item.kind == .package || item.fileExtension.isEmpty,
              let url = entry.resource.localURL else { return generic }

        let path = url.path(percentEncoded: false)
        if let cached = byPath.object(forKey: path as NSString) { return cached }
        if loading.insert(path).inserted {
            Task.detached(priority: .utility) {
                let image = NSWorkspace.shared.icon(forFile: path)
                await MainActor.run {
                    let cache = IconCache.shared
                    cache.loading.remove(path)
                    cache.byPath.setObject(image, forKey: path as NSString)
                    loaded()
                }
            }
        }
        return generic
    }

    private func genericIcon(for item: FileItem) -> NSImage {
        let key: String
        let type: UTType
        if item.isDirectoryLike {
            key = "/folder"
            type = .folder
        } else if item.kind == .package {
            key = "/package." + item.fileExtension
            type = UTType(filenameExtension: item.fileExtension) ?? .package
        } else if item.fileExtension.isEmpty {
            key = "/data"
            type = .data
        } else {
            key = item.fileExtension
            type = UTType(filenameExtension: item.fileExtension) ?? .data
        }
        if let cached = byType[key] { return cached }
        let image = NSWorkspace.shared.icon(for: type)
        byType[key] = image
        return image
    }
}
