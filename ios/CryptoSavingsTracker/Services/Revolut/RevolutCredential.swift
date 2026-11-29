import Foundation
import Security

enum RevolutRuntime {
    static var isIsolated: Bool {
        PersistenceRuntimeEnvironment.current().isTestRun || !BootstrapLaunchContext.current().runsProductionFeatures
    }
}

struct RevolutCredential: Codable, Sendable {
    let appID: UUID
    let pem: Data
    var cloudOwner: String?
    var importID: UUID?

    private static let maximumFileSize = 32_768

    static func importFile(_ url: URL) throws -> RevolutCredential {
        guard url.isFileURL, url.pathExtension.lowercased() == "pem",
              let appID = UUID(uuidString: url.deletingPathExtension().lastPathComponent) else {
            throw RevolutCredentialError.invalidFilename
        }
        let hasSecurityScope = url.startAccessingSecurityScopedResource()
        defer { if hasSecurityScope { url.stopAccessingSecurityScopedResource() } }

        let pem: Data
        do {
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard values.isRegularFile == true, values.isSymbolicLink != true else {
                throw RevolutCredentialError.unreadableFile
            }
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            pem = try file.read(upToCount: maximumFileSize + 1) ?? Data()
        } catch {
            throw RevolutCredentialError.unreadableFile
        }
        let credential = RevolutCredential(appID: appID, pem: pem)
        _ = try credential.privateKey()
        return credential
    }

    func sign(_ payload: Data) throws -> Data {
        let key = try privateKey()
        guard let signature = SecKeyCreateSignature(key, .rsaSignatureMessagePKCS1v15SHA256, payload as CFData, nil) else {
            throw RevolutCredentialError.cannotSign
        }
        return signature as Data
    }

    private func privateKey() throws -> SecKey {
        guard pem.count <= Self.maximumFileSize else { throw RevolutCredentialError.fileTooLarge }
        let data = try privateKeyDER()
        var keyContainer = DERReader(Array(data)[...])
        guard keyContainer.element(0x30) != nil, keyContainer.isAtEnd else {
            throw RevolutCredentialError.invalidPrivateKey
        }
        let attributes: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
            kSecAttrKeyClass as String: kSecAttrKeyClassPrivate
        ]
        guard let key = SecKeyCreateWithData(data as CFData, attributes as CFDictionary, nil),
              let keySize = (SecKeyCopyAttributes(key) as? [String: Any])?[kSecAttrKeySizeInBits as String] as? Int,
              keySize >= 2048 else {
            throw RevolutCredentialError.invalidPrivateKey
        }
        return key
    }

    private func privateKeyDER() throws -> Data {
        guard let text = String(data: pem, encoding: .ascii) else { throw RevolutCredentialError.invalidPrivateKey }
        let lines = text.trimmingCharacters(in: .whitespacesAndNewlines).split(whereSeparator: \.isNewline)
        guard lines.count >= 3, let bytes = Data(base64Encoded: lines.dropFirst().dropLast().joined()) else {
            throw RevolutCredentialError.invalidPrivateKey
        }
        switch (lines.first, lines.last) {
        case ("-----BEGIN RSA PRIVATE KEY-----", "-----END RSA PRIVATE KEY-----"):
            return bytes
        case ("-----BEGIN PRIVATE KEY-----", "-----END PRIVATE KEY-----"):
            return try Self.unwrapPKCS8(bytes)
        default:
            throw RevolutCredentialError.invalidPrivateKey
        }
    }

    private static func unwrapPKCS8(_ data: Data) throws -> Data {
        var container = DERReader(Array(data)[...])
        guard let sequence = container.element(0x30), container.isAtEnd else {
            throw RevolutCredentialError.invalidPrivateKey
        }
        var body = DERReader(sequence)
        guard let version = body.element(0x02), version.count == 1, version.first == 0 || version.first == 1,
              let algorithm = body.element(0x30), let key = body.element(0x04) else {
            throw RevolutCredentialError.invalidPrivateKey
        }
        var identifier = DERReader(algorithm)
        let rsaEncryptionOID: [UInt8] = [0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x01, 0x01]
        guard identifier.element(0x06)?.elementsEqual(rsaEncryptionOID) == true,
              identifier.isAtEnd || identifier.element(0x05)?.isEmpty == true,
              identifier.isAtEnd else {
            throw RevolutCredentialError.invalidPrivateKey
        }
        if body.nextTag == 0xa0 { _ = body.element(0xa0) }
        if version.first == 1, body.nextTag == 0x81 { _ = body.element(0x81) }
        guard body.isAtEnd else { throw RevolutCredentialError.invalidPrivateKey }
        return Data(key)
    }
}

private struct DERReader {
    private let bytes: ArraySlice<UInt8>
    private var position: Int

    init(_ bytes: ArraySlice<UInt8>) {
        self.bytes = bytes
        position = bytes.startIndex
    }

    var isAtEnd: Bool { position == bytes.endIndex }
    var nextTag: UInt8? { isAtEnd ? nil : bytes[position] }

    mutating func element(_ expectedTag: UInt8) -> ArraySlice<UInt8>? {
        let start = position
        guard let tag = byte(), tag == expectedTag, let firstLength = byte() else {
            position = start
            return nil
        }
        var length = Int(firstLength)
        if length >= 128 {
            let octets = length & 0x7f
            guard (1...4).contains(octets), octets <= bytes.endIndex - position, nextTag != 0 else {
                position = start
                return nil
            }
            length = 0
            for octet in bytes[position..<(position + octets)] {
                length = length * 256 + Int(octet)
            }
            position += octets
            guard length >= 128 else {
                position = start
                return nil
            }
        }
        guard length <= bytes.endIndex - position else {
            position = start
            return nil
        }
        let result = bytes[position..<(position + length)]
        position += length
        return result
    }

    private mutating func byte() -> UInt8? {
        guard let value = nextTag else { return nil }
        position += 1
        return value
    }
}

@MainActor
protocol RevolutStoring {
    static func exists(_ item: RevolutLocalStore.Item) throws -> Bool
    static func load<T: Decodable>(_ type: T.Type, for item: RevolutLocalStore.Item) throws -> T?
    static func save<T: Encodable>(_ value: T, for item: RevolutLocalStore.Item) throws
    static func remove(_ item: RevolutLocalStore.Item) throws
}

extension RevolutStoring {
    static func removeUnusedCredential() throws {
        guard RevolutAssetBalanceFlow.canChangeCredential(in: self),
              try !exists(.link), try !exists(.pendingSession) else { throw RevolutCredentialError.connectionInUse }
        try remove(.credential)
    }
}

enum RevolutLocalStore: RevolutStoring {
    enum Item: String {
        case credential
        case link
        case sourceDevice
        case pendingSession
    }

    static func exists(_ item: Item) throws -> Bool {
        let status = SecItemCopyMatching(query(for: item) as CFDictionary, nil)
        if status == errSecItemNotFound { return false }
        guard status == errSecSuccess else { throw RevolutCredentialError.storageUnavailable }
        return true
    }

    static func load<T: Decodable>(_ type: T.Type, for item: Item) throws -> T? {
        var request = query(for: item)
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw RevolutCredentialError.storageUnavailable }
        guard let data = result as? Data, let value = try? JSONDecoder().decode(type, from: data) else {
            throw RevolutCredentialError.invalidStoredData
        }
        return value
    }

    static func save<T: Encodable>(_ value: T, for item: Item) throws {
        guard let data = try? JSONEncoder().encode(value) else { throw RevolutCredentialError.invalidStoredData }
        let request = query(for: item)
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        var newItem = request
        for (key, value) in attributes { newItem[key] = value }
        let status = SecItemAdd(newItem as CFDictionary, nil)
        if status == errSecDuplicateItem {
            guard SecItemUpdate(request as CFDictionary, attributes as CFDictionary) == errSecSuccess else {
                throw RevolutCredentialError.storageUnavailable
            }
        } else if status != errSecSuccess {
            throw RevolutCredentialError.storageUnavailable
        }
    }

    static func remove(_ item: Item) throws {
        let status = SecItemDelete(query(for: item) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw RevolutCredentialError.storageUnavailable
        }
    }

    private static func query(for item: Item) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: RevolutRuntime.isIsolated
                ? "com.cryptosavingstracker.revolut.tests" : "com.cryptosavingstracker.revolut",
            kSecAttrAccount as String: item.rawValue,
            kSecAttrSynchronizable as String: false
        ]
        #if os(macOS)
        query[kSecUseDataProtectionKeychain as String] = true
        #endif
        return query
    }
}

enum RevolutCredentialError: LocalizedError {
    case invalidFilename
    case unreadableFile
    case fileTooLarge
    case invalidPrivateKey
    case cannotSign
    case invalidStoredData
    case storageUnavailable
    case connectionInUse

    var errorDescription: String? {
        switch self {
        case .invalidFilename: "Choose the UUID-named .pem file downloaded from Enable Banking."
        case .unreadableFile: "The private key file could not be read."
        case .fileTooLarge: "The private key file is too large."
        case .invalidPrivateKey: "The file must contain an unencrypted RSA private key of at least 2048 bits."
        case .cannotSign: "The private key could not sign the Revolut request."
        case .invalidStoredData: "The stored Revolut connection could not be read."
        case .storageUnavailable: "The device Keychain is unavailable."
        case .connectionInUse: "Disconnect Revolut before removing its key."
        }
    }
}
