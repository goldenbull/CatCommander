import CatCore
import Foundation
import PLzmaSDK

/// 7-Zip archives via PLzmaSDK, including AES-encrypted contents and encrypted file lists.
public struct SevenZipPlugin: ContainerFormatPlugin {
    public let id = "7z"
    public let fileExtensions = ["7z"]

    public init() {}

    public func canOpen(header: Data) -> Bool {
        header.starts(with: [0x37, 0x7A, 0xBC, 0xAF, 0x27, 0x1C])
    }

    public func open(_ file: URL, password: String?) throws -> any ArchiveReader {
        let decoder = try SevenZipReader.openDecoder(file, password: password)
        return try SevenZipReader(file: file, decoder: decoder, password: password)
    }
}

final class SevenZipReader: ArchiveReader, @unchecked Sendable {
    private let file: URL
    /// The decoder the listing came from, and the password it was opened with. Extraction with
    /// another password opens a fresh decoder (PLzma takes the password before opening).
    private var decoder: Decoder
    private var decoderPassword: String?
    private let items: [ArchiveEntry]

    init(file: URL, decoder: Decoder, password: String?) throws {
        self.file = file
        self.decoder = decoder
        self.decoderPassword = password
        let list = try Self.mapErrors(file) { try decoder.items() }
        var entries: [ArchiveEntry] = []
        for index in 0..<list.count {
            let item = try list.item(at: index)
            let size = Int64(clamping: item.size)
            let packed = Int64(clamping: item.packSize)
            entries.append(ArchiveEntry(
                path: try item.path().description,
                isDirectory: item.isDir,
                size: size,
                packedSize: packed > 0 ? packed : nil,
                modified: item.modificationDate.timeIntervalSince1970 > 0 ? item.modificationDate : nil,
                isEncrypted: item.encrypted,
                index: Int(item.index)
            ))
        }
        self.items = entries
    }

    func entries() throws -> [ArchiveEntry] { items }

    func extract(_ entry: ArchiveEntry, to destination: URL, password: String?) throws {
        if entry.isEncrypted, password == nil, decoderPassword == nil {
            throw FileSystemError.passwordRequired(file.path(percentEncoded: false))
        }
        if let password, password != decoderPassword {
            decoder = try Self.openDecoder(file, password: password)
            decoderPassword = password
        }
        try Self.mapErrors(file, encrypted: entry.isEncrypted) {
            let item = try decoder.item(at: Size(entry.index))
            let streams = try ItemOutStreamArray()
            try streams.add(item: item, stream: try OutStream(path: Path(destination.path(percentEncoded: false))))
            guard try decoder.extract(itemsToStreams: streams) else {
                throw FileSystemError.failed("Cannot extract \(entry.path)")
            }
        }
    }

    static func openDecoder(_ file: URL, password: String?) throws -> Decoder {
        let path = file.path(percentEncoded: false)
        do {
            return try openDecoderMappingErrors(file, path: path, password: password)
        } catch FileSystemError.wrongPassword where password == nil {
            throw FileSystemError.passwordRequired(path)
        }
    }

    private static func openDecoderMappingErrors(_ file: URL, path: String, password: String?) throws -> Decoder {
        try mapErrors(file, encrypted: true) {
            let decoder = try Decoder(stream: try InStream(path: Path(path)), fileType: .sevenZ)
            if let password { try decoder.setPassword(password) }
            guard try decoder.open() else {
                // An encrypted file list can't be read without (the right) password.
                throw password == nil ? FileSystemError.passwordRequired(path) : FileSystemError.wrongPassword(path)
            }
            return decoder
        }
    }

    /// PLzma reports a wrong or missing password as a generic failure; when the entry or list is
    /// encrypted that's by far the likeliest cause.
    @discardableResult
    static func mapErrors<T>(_ file: URL, encrypted: Bool = false, _ body: () throws -> T) throws -> T {
        do {
            return try body()
        } catch let error as FileSystemError {
            throw error
        } catch let error as Exception {
            let path = file.path(percentEncoded: false)
            if encrypted, error.code == .internal || error.code == .unknown || error.code == .io {
                Log.fileSystem.notice("7z \(path, privacy: .public): \(error.what, privacy: .public) \(error.reason, privacy: .public)")
                throw FileSystemError.wrongPassword(path)
            }
            throw FileSystemError.failed("\(file.lastPathComponent): \(error.what) \(error.reason)")
        }
    }
}
