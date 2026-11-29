#if REVOLUT_SANDBOX
import CryptoKit
import Foundation

/// A proof belongs to one live nearby connection. Re-check its signer against current
/// Keychain trust and canonicalize the original file again immediately before sending.
struct RevolutBridgePeerProof: Codable {
    let nonce: UUID
    let keyID: String
    let agreementKey: Data
    let signature: String

    static func challenge(_ nonce: UUID, agreementKey: Data) -> Data {
        Data("CryptoSavingsTracker.nearby.recipient.v1|\(BridgeCapabilityManifest.current().appModelSchemaVersion)|\(nonce.uuidString)|\(agreementKey.base64EncodedString())".utf8)
    }

    func verifiedDevice(challenge: UUID, trusted: [TrustedBridgeDevice], using identity: BridgePackageSigning) throws -> TrustedBridgeDevice {
        guard challenge == nonce,
              let device = trusted.first(where: {
                  $0.signingKeyID == keyID && $0.trustState == .active &&
                  $0.sandboxModelVersion == BridgeCapabilityManifest.current().appModelSchemaVersion
              }), let key = device.publicKeyRepresentation, let raw = Data(base64Encoded: key),
              device.fingerprint == LocalBridgeIdentityStore.fingerprint(publicKeyData: raw) else {
            throw RevolutBoundary.Error.incompatibleBridge
        }
        try identity.verify(signature: signature, payload: Self.challenge(nonce, agreementKey: agreementKey), publicKeyRepresentation: key)
        return device
    }
}

/// An authenticated recipient's ephemeral key also encrypts the bytes. Multipeer's
/// transport encryption alone identifies a connection, not the paired app identity.
struct RevolutBridgePacket: Codable {
    let nonce: UUID
    let senderKey: Data
    let ciphertext: Data

    private static func key(_ secret: SharedSecret, nonce: UUID) -> SymmetricKey {
        secret.hkdfDerivedSymmetricKey(using: SHA256.self, salt: Data(nonce.uuidString.utf8),
                                       sharedInfo: Data("CryptoSavingsTracker.nearby.artifact.v1".utf8), outputByteCount: 32)
    }

    init(bytes: Data, recipient: RevolutBridgePeerProof) throws {
        let sender = P256.KeyAgreement.PrivateKey()
        let publicKey = try P256.KeyAgreement.PublicKey(x963Representation: recipient.agreementKey)
        let secret = try sender.sharedSecretFromKeyAgreement(with: publicKey)
        nonce = recipient.nonce
        senderKey = sender.publicKey.x963Representation
        guard let encrypted = try AES.GCM.seal(bytes, using: Self.key(secret, nonce: nonce)).combined
        else { throw RevolutBoundary.Error.incompatibleBridge }
        ciphertext = encrypted
    }

    func open(expected: UUID, using key: P256.KeyAgreement.PrivateKey) throws -> Data {
        guard expected == nonce else { throw RevolutBoundary.Error.incompatibleBridge }
        let publicKey = try P256.KeyAgreement.PublicKey(x963Representation: senderKey)
        let secret = try key.sharedSecretFromKeyAgreement(with: publicKey)
        return try AES.GCM.open(AES.GCM.SealedBox(combined: ciphertext), using: Self.key(secret, nonce: nonce))
    }
}

@MainActor
enum RevolutBridgeHandoff {
    static func canonicalBytes(_ raw: Data, excluding ids: RevolutDisclosureIDs) throws -> Data {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        let wire = try bridgeNormalizedCanonicalDecodingData(raw)
        if let package = try? decoder.decode(SignedImportPackage.self, from: wire) {
            guard package.canonicalEncodingVersion == package.snapshotEnvelope.manifest.canonicalEncodingVersion,
                  package.snapshotID == package.snapshotEnvelope.manifest.snapshotID,
                  package.packageID == (try package.computedPackageID()),
                  package.editedDatasetFingerprint == (try package.snapshotEnvelope.computedDatasetFingerprint())
            else { throw RevolutBoundary.Error.incompatibleBridge }
            try RevolutBoundary.validateBridge(package.snapshotEnvelope, excluding: ids)
            return try package.canonicalEncodingData()
        }
        let snapshot = try decoder.decode(SnapshotEnvelope.self, from: wire)
        try RevolutBoundary.validateBridge(snapshot, excluding: ids)
        // Never hand out the original URL or unknown fields discarded by typed decoding.
        return try snapshot.canonicalEncodingData()
    }

    static func deliver(from url: URL, expectedKey: String, refresh: () async throws -> RevolutDisclosureIDs,
                        recipient: () throws -> (TrustedBridgeDevice, RevolutBridgePeerProof), send: (RevolutBridgePacket) throws -> Void) async throws {
        let ids = try await refresh()
        let (peer, proof) = try recipient()
        guard proof.keyID == expectedKey, peer.signingKeyID == expectedKey, peer.trustState == .active,
              peer.sandboxModelVersion == BridgeCapabilityManifest.current().appModelSchemaVersion else {
            throw RevolutBoundary.Error.incompatibleBridge
        }
        let bytes = try canonicalBytes(Data(contentsOf: url), excluding: ids)
        try send(RevolutBridgePacket(bytes: bytes, recipient: proof))
    }
}
#endif
