import Foundation
import Security
import XCTest
@testable import CryptoSavingsTracker

final class RevolutCredentialTests: XCTestCase {
    func testImportsBothRSAContainersAndProducesRS256Signatures() throws {
        let key = try makeRSAKey(size: 2048)
        let publicKey = try XCTUnwrap(SecKeyCopyPublicKey(key))
        let pkcs1 = try XCTUnwrap(SecKeyCopyExternalRepresentation(key, nil) as Data?)
        let rsaAlgorithm = Data([0x30, 0x0d, 0x06, 0x09, 0x2a, 0x86, 0x48, 0x86, 0xf7,
                                 0x0d, 0x01, 0x01, 0x01, 0x05, 0x00])
        let pkcs8 = tlv(0x30, Data([0x02, 0x01, 0x00]) + rsaAlgorithm + tlv(0x04, pkcs1))
        let appID = UUID()
        let payload = Data("header.payload".utf8)

        for (label, encodedKey) in [("RSA PRIVATE KEY", pkcs1), ("PRIVATE KEY", pkcs8)] {
            let credential = try importPEM(label, encodedKey, filename: appID.uuidString + ".pem")
            XCTAssertEqual(credential.appID, appID)
            let signature = try credential.sign(payload)
            XCTAssertTrue(SecKeyVerifySignature(publicKey, .rsaSignatureMessagePKCS1v15SHA256,
                                                payload as CFData, signature as CFData, nil))
        }
    }

    func testRejectsAnInvalidFilenameAndAnOversizedFile() throws {
        let data = Data(repeating: 0x41, count: 32_769)
        XCTAssertThrowsError(try importPEM("PRIVATE KEY", data, filename: "unidentified.pem")) { error in
            guard case RevolutCredentialError.invalidFilename = error else { return XCTFail("Expected UUID validation") }
        }
        XCTAssertThrowsError(try importPEM("PRIVATE KEY", data, filename: UUID().uuidString + ".pem")) { error in
            guard case RevolutCredentialError.fileTooLarge = error else { return XCTFail("Expected file size validation") }
        }
    }

    func testRejectsWeakRSAAndMalformedPKCS8() throws {
        let weakKey = try makeRSAKey(size: 1024)
        let pkcs1 = try XCTUnwrap(SecKeyCopyExternalRepresentation(weakKey, nil) as Data?)
        let filename = UUID().uuidString + ".pem"
        XCTAssertThrowsError(try importPEM("RSA PRIVATE KEY", pkcs1, filename: filename))
        XCTAssertThrowsError(try importPEM("PRIVATE KEY", Data([0x30, 0xff]), filename: filename))
    }

    func testRejectsTrailingDataAfterPKCS1() throws {
        let key = try makeRSAKey(size: 2048)
        let pkcs1 = try XCTUnwrap(SecKeyCopyExternalRepresentation(key, nil) as Data?)
        XCTAssertThrowsError(try importPEM("RSA PRIVATE KEY", pkcs1 + Data([0]), filename: UUID().uuidString + ".pem"))
    }

    private func makeRSAKey(size: Int) throws -> SecKey {
        let attributes = [kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
                          kSecAttrKeySizeInBits as String: size] as [String: Any]
        return try XCTUnwrap(SecKeyCreateRandomKey(attributes as CFDictionary, nil))
    }

    private func importPEM(_ label: String, _ data: Data, filename: String) throws -> RevolutCredential {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent(filename)
        let pem = "-----BEGIN \(label)-----\n\(data.base64EncodedString())\n-----END \(label)-----\n"
        try Data(pem.utf8).write(to: url, options: .atomic)
        return try RevolutCredential.importFile(url)
    }

    private func tlv(_ tag: UInt8, _ data: Data) -> Data {
        if data.count < 128 {
            return Data([tag, UInt8(data.count)]) + data
        }
        return Data([tag, 0x82, UInt8(data.count >> 8), UInt8(data.count & 0xff)]) + data
    }
}
