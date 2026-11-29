import Foundation

enum LocalBridgeFile {
    private static let maximumMiB = 32
    private static let sizeLimit = maximumMiB * 1_024 * 1_024

    enum AccessError: LocalizedError {
        case tooLarge
        case notRegularFile

        var errorDescription: String? {
            switch self {
            case .tooLarge:
                return "Local Bridge files must be \(LocalBridgeFile.maximumMiB) MiB or smaller."
            case .notRegularFile:
                return "Select a Local Bridge file."
            }
        }
    }

    static func read(from url: URL) throws -> Data {
        let fileURL = url.resolvingSymlinksInPath()
        let values = try fileURL.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        guard values.isRegularFile == true else { throw AccessError.notRegularFile }
        if let fileSize = values.fileSize, fileSize > sizeLimit { throw AccessError.tooLarge }

        // The file can change after reading its metadata.
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }
        var data = Data()
        while let chunk = try handle.read(upToCount: min(64 * 1_024, sizeLimit - data.count + 1)),
              !chunk.isEmpty {
            data.append(chunk)
            try validateSize(data)
        }
        return data
    }

    static func write(_ data: Data, to url: URL) throws {
        try validateSize(data)
        try data.write(to: url, options: .atomic)
    }

    static func validateSize(_ data: Data) throws {
        guard data.count <= sizeLimit else { throw AccessError.tooLarge }
    }
}
