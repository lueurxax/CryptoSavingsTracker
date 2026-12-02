import Foundation
import SwiftData
import Testing
@testable import CryptoSavingsTracker

@MainActor
struct BridgeImportValidationServiceTests {
    @Test("Validation returns review-required status for package built from authoritative snapshot")
    func trustedSignedPackageProducesReview() throws {
        let fixture = try makeFixture()
        let package = try fixture.makePlaceholderPackage()

        let status = try fixture.service.review(
            package: package,
            trustedDevice: fixture.trustedDevice,
            currentSnapshot: fixture.snapshot
        )

        #expect(status.requiresOperatorReview)
        #expect(status.validationStatus == .warnings || status.validationStatus == .passed)
        #expect(status.reviewSummaryDTO != nil)
        #expect(status.importReviewSummary != nil)
        #expect(status.driftStatus == .none)
        #expect(status.reviewSummaryDTO?.package.signatureStatus == .valid)
        #expect(status.validationWarnings.contains(where: { $0.contains("Cryptographic signature verification is not implemented") }) == false)
    }

    @Test("Validation marks packages as signer-untrusted when the trusted device does not match")
    func signerMismatchIsUntrusted() throws {
        let fixture = try makeFixture(displayName: "Signing Mac")
        let reviewerTrustedDevice = try makeTrustedDevice(
            displayName: "Review Mac",
            signingService: fixture.signingService
        )
        let package = try fixture.makePlaceholderPackage()

        let status = try fixture.service.review(
            package: package,
            trustedDevice: reviewerTrustedDevice,
            currentSnapshot: fixture.snapshot
        )

        #expect(status.validationStatus == .failed)
        #expect(status.reviewSummaryDTO?.package.signatureStatus == .signerUntrusted)
        #expect(status.blockingIssues.contains(where: { $0.contains("signer is not an active trusted device") || $0.contains("signing key does not match") }))
    }

    @Test("Validation rejects legacy v1 canonical encoding after the provenance schema upgrade")
    func legacyCanonicalEncodingFailsValidation() throws {
        let fixture = try makeFixture()
        let basePackage = try fixture.makePlaceholderPackage()
        let package = try signBridgeTestPackage(
            SignedImportPackage(
                packageID: basePackage.packageID,
                snapshotID: basePackage.snapshotID,
                canonicalEncodingVersion: "bridge-snapshot-v1",
                baseDatasetFingerprint: basePackage.baseDatasetFingerprint,
                editedDatasetFingerprint: basePackage.editedDatasetFingerprint,
                snapshotEnvelope: basePackage.snapshotEnvelope,
                signingKeyID: basePackage.signingKeyID,
                signingAlgorithm: basePackage.signingAlgorithm,
                signerPublicKeyRepresentation: basePackage.signerPublicKeyRepresentation,
                signedAt: basePackage.signedAt,
                signature: ""
            ),
            signingService: fixture.signingService
        )

        let status = try fixture.service.review(
            package: package,
            trustedDevice: fixture.trustedDevice,
            currentSnapshot: fixture.snapshot
        )

        #expect(status.validationStatus == .failed)
        #expect(status.blockingIssues.contains(where: { $0.contains("incompatible") || $0.contains("supported range") }))
    }

    @Test("schema v2 is rejected by legacy max-v1 clients and future schemas remain rejected")
    func unsupportedSnapshotSchemasFailValidation() throws {
        let fixture = try makeFixture()
        let currentSnapshot = fixture.snapshot
        let schemaV2Package = try fixture.service.makePlaceholderPackage(
            from: currentSnapshot,
            trustedDevice: fixture.trustedDevice
        )
        let legacyService = LocalBridgeImportValidationService(
            snapshotExportService: fixture.exporter,
            capabilityManifest: BridgeCapabilityManifest(
                bridgeProtocolVersion: 1,
                minimumSupportedCanonicalEncodingVersion: "bridge-snapshot-v1",
                maximumSupportedCanonicalEncodingVersion: "bridge-snapshot-v1",
                minimumSupportedSnapshotSchemaVersion: 1,
                maximumSupportedSnapshotSchemaVersion: 1,
                appModelSchemaVersion: "cloudkit-model-v1",
                appBuild: "legacy"
            ),
            signingService: fixture.signingService
        )

        let legacyStatus = try legacyService.review(
            package: schemaV2Package,
            trustedDevice: fixture.trustedDevice,
            currentSnapshot: currentSnapshot
        )
        #expect(legacyStatus.validationStatus == .failed)
        #expect(legacyStatus.blockingIssues.contains { $0.contains("Snapshot schema v2") })

        let futureVersion = BridgeCapabilityManifest.current().maximumSupportedSnapshotSchemaVersion + 1
        let futureSnapshot = try snapshot(currentSnapshot, withSchemaVersion: futureVersion)
        let futurePackage = try fixture.service.makePlaceholderPackage(
            from: futureSnapshot,
            trustedDevice: fixture.trustedDevice
        )
        let futureStatus = try fixture.service.review(
            package: futurePackage,
            trustedDevice: fixture.trustedDevice,
            currentSnapshot: currentSnapshot
        )
        #expect(futureStatus.validationStatus == .failed)
        #expect(futureStatus.blockingIssues.contains { $0.contains("Snapshot schema v\(futureVersion)") })
    }

    @Test("Validation rejects an unsigned completion payload injected into a signed schema v1 package")
    func schemaV1InjectedCompletionPayloadFailsValidation() throws {
        let fixture = try makeFixture()
        let schemaV1Snapshot = try snapshot(fixture.snapshot, withSchemaVersion: 1)
        #expect(schemaV1Snapshot.goals.allSatisfy { $0.completionSnapshotData == nil })

        let signedPackage = try fixture.service.makePlaceholderPackage(
            from: schemaV1Snapshot,
            trustedDevice: fixture.trustedDevice
        )
        let injectedPackage = try injectSerializedCompletionPayload(
            Data("unsigned-completion-payload".utf8),
            into: signedPackage
        )

        #expect(injectedPackage.packageID == signedPackage.packageID)
        #expect(injectedPackage.signature == signedPackage.signature)
        #expect(injectedPackage.editedDatasetFingerprint == signedPackage.editedDatasetFingerprint)
        #expect(injectedPackage.snapshotEnvelope.goals.contains { $0.completionSnapshotData != nil })

        let status = try fixture.service.review(
            package: injectedPackage,
            trustedDevice: fixture.trustedDevice,
            currentSnapshot: schemaV1Snapshot
        )

        #expect(status.reviewSummaryDTO?.package.signatureStatus == .valid)
        #expect(status.validationStatus == .failed)
        #expect(status.blockingIssues.contains {
            $0.contains("schema v1") && $0.contains("completion snapshot payload")
        })
    }

    @Test("Validation detects drift when base fingerprint differs from current authoritative snapshot")
    func driftConflictDetected() throws {
        let fixture = try makeFixture()
        let basePackage = try fixture.makePlaceholderPackage()
        let package = try signBridgeTestPackage(
            SignedImportPackage(
                packageID: basePackage.packageID,
                snapshotID: basePackage.snapshotID,
                canonicalEncodingVersion: basePackage.canonicalEncodingVersion,
                baseDatasetFingerprint: "different-base-fingerprint",
                editedDatasetFingerprint: basePackage.editedDatasetFingerprint,
                snapshotEnvelope: basePackage.snapshotEnvelope,
                signingKeyID: basePackage.signingKeyID,
                signingAlgorithm: basePackage.signingAlgorithm,
                signerPublicKeyRepresentation: basePackage.signerPublicKeyRepresentation,
                signedAt: basePackage.signedAt,
                signature: ""
            ),
            signingService: fixture.signingService
        )

        let status = try fixture.service.review(
            package: package,
            trustedDevice: fixture.trustedDevice,
            currentSnapshot: fixture.snapshot
        )

        #expect(status.driftStatus == .conflicting)
        #expect(status.blockingIssues.contains(where: { $0.contains("authoritative CloudKit dataset changed") }))
    }

    @Test("SignedImportPackage changedEntityCounts helper reflects expanded envelope payload")
    func changedEntityCountsFromEnvelope() throws {
        let fixture = try makeFixture()
        let package = try fixture.makePlaceholderPackage()

        let counts = package.changedEntityCounts

        #expect(counts["Goal"] == fixture.snapshot.goals.count)
        #expect(counts["Transaction"] == fixture.snapshot.transactions.count)
        #expect(counts["Asset"] == fixture.snapshot.assets.count)
    }

    @Test("Canonical package body omits package metadata keys")
    func canonicalPackageBodyOmitsPackageMetadata() throws {
        let fixture = try makeFixture()
        let package = try fixture.makePlaceholderPackage()

        let body = String(decoding: try package.canonicalPackageBodyData(), as: UTF8.self)
        #expect(body.contains("\"packageID\"") == false)
        #expect(body.contains("\"signature\"") == false)
        #expect(body.contains("\"signingAlgorithm\"") == false)
        #expect(body.contains("\"signerPublicKeyRepresentation\"") == false)
        let signingPayload = String(decoding: try package.signingPayloadData(), as: UTF8.self)
        #expect(signingPayload.contains("\"packageID\""))
        #expect(signingPayload.contains("\"signature\":null"))
        #expect(signingPayload.contains("\"signingAlgorithm\"") == false)
        #expect(signingPayload.contains("\"signerPublicKeyRepresentation\"") == false)
    }

    @Test("Canonical snapshot uses lexicographic nested key order and explicit null optionals")
    func canonicalSnapshotUsesLexicographicNestedKeysAndNullOptionals() throws {
        let snapshot = try makeSnapshot(using: LocalBridgeSnapshotExportService())
        let canonical = String(
            decoding: try snapshot.canonicalEncodingData(forFingerprinting: false),
            as: UTF8.self
        )

        let goalStart = try (#require(canonical.range(of: "\"goals\":[{"))).upperBound
        let goalTail = String(canonical[goalStart...])
        let goalEndOffset = try (#require(goalTail.firstIndex(of: "}"))).utf16Offset(in: goalTail)
        let goalObject = String(goalTail.prefix(goalEndOffset))
        let goalNSString = goalObject as NSString

        let currencyRange = goalNSString.range(of: "\"currency\":")
        let deadlineRange = goalNSString.range(of: "\"deadline\":")
        let emojiRange = goalNSString.range(of: "\"emoji\":null")
        let descriptionRange = goalNSString.range(of: "\"goalDescription\":null")
        let idRange = goalNSString.range(of: "\"id\":")
        let recordStateRange = goalNSString.range(of: "\"recordState\":")
        let startDateRange = goalNSString.range(of: "\"startDate\":")

        #expect(currencyRange.location != NSNotFound)
        #expect(deadlineRange.location != NSNotFound)
        #expect(emojiRange.location != NSNotFound)
        #expect(descriptionRange.location != NSNotFound)
        #expect(idRange.location != NSNotFound)
        #expect(recordStateRange.location != NSNotFound)
        #expect(startDateRange.location != NSNotFound)
        #expect(currencyRange.location < deadlineRange.location)
        #expect(deadlineRange.location < emojiRange.location)
        #expect(emojiRange.location < descriptionRange.location)
        #expect(descriptionRange.location < idRange.location)
        #expect(recordStateRange.location < startDateRange.location)
    }

    @Test("Validation emits concrete entity delta counts for edited packages")
    func concreteEntityDeltasReflectChangedEntities() throws {
        let fixture = try makeFixture()
        let baseSnapshot = fixture.snapshot
        let editedSnapshot = try makePhase2BridgeEditedSnapshot(from: baseSnapshot, includeExecutionHistory: false)
        let package = try signBridgeTestPackage(
            SignedImportPackage(
                packageID: "",
                snapshotID: editedSnapshot.manifest.snapshotID,
                canonicalEncodingVersion: editedSnapshot.manifest.canonicalEncodingVersion,
                baseDatasetFingerprint: baseSnapshot.manifest.baseDatasetFingerprint,
                editedDatasetFingerprint: editedSnapshot.manifest.baseDatasetFingerprint,
                snapshotEnvelope: editedSnapshot,
                signingKeyID: fixture.trustedDevice.signingKeyID ?? "",
                signingAlgorithm: fixture.trustedDevice.signingAlgorithm ?? "P256.Signing.ECDSA.SHA256",
                signerPublicKeyRepresentation: fixture.trustedDevice.publicKeyRepresentation ?? "",
                signedAt: .now,
                signature: ""
            ),
            signingService: fixture.signingService
        )

        let status = try fixture.service.review(
            package: package,
            trustedDevice: fixture.trustedDevice,
            currentSnapshot: baseSnapshot
        )

        let deltasByName = Dictionary(uniqueKeysWithValues: status.reviewSummaryDTO?.entityDeltas.map { ($0.entityName, $0) } ?? [])
        #expect(deltasByName["Goal"]?.changedCount == 0)
        #expect(deltasByName["Asset"]?.changedCount == 1)
        #expect(deltasByName["Transaction"]?.changedCount == 1)
        #expect(deltasByName["MonthlyPlan"]?.changedCount == 0)
        #expect(status.reviewSummaryDTO?.package.signatureStatus == .valid)
    }

    @Test("Validation fails when signed import package signature is tampered")
    func tamperedSignatureFailsValidation() throws {
        let fixture = try makeFixture()
        let basePackage = try fixture.makePlaceholderPackage()
        let tamperedPackage = SignedImportPackage(
            packageID: basePackage.packageID,
            snapshotID: basePackage.snapshotID,
            canonicalEncodingVersion: basePackage.canonicalEncodingVersion,
            baseDatasetFingerprint: basePackage.baseDatasetFingerprint,
            editedDatasetFingerprint: basePackage.editedDatasetFingerprint,
            snapshotEnvelope: basePackage.snapshotEnvelope,
            signingKeyID: basePackage.signingKeyID,
            signingAlgorithm: basePackage.signingAlgorithm,
            signerPublicKeyRepresentation: basePackage.signerPublicKeyRepresentation,
            signedAt: basePackage.signedAt,
            signature: Data("tampered-signature".utf8).base64EncodedString()
        )

        let status = try fixture.service.review(
            package: tamperedPackage,
            trustedDevice: fixture.trustedDevice,
            currentSnapshot: fixture.snapshot
        )

        #expect(status.validationStatus == .failed)
        #expect(status.reviewSummaryDTO?.package.signatureStatus == .invalid)
        #expect(status.blockingIssues.contains(where: { $0.contains("signature verification failed") }))
    }

    @MainActor
    private struct Fixture {
        let snapshot: SnapshotEnvelope
        let exporter: LocalBridgeSnapshotExportService
        let signingService: Phase2BridgeSigningService
        let trustedDevice: TrustedBridgeDevice
        let service: LocalBridgeImportValidationService

        func makePlaceholderPackage() throws -> SignedImportPackage {
            try service.makePlaceholderPackage(from: snapshot, trustedDevice: trustedDevice)
        }
    }

    private func makeFixture(displayName: String = "MacBook Pro") throws -> Fixture {
        let exporter = LocalBridgeSnapshotExportService()
        let snapshot = try makeSnapshot(using: exporter)
        let signingService = Phase2BridgeSigningService()
        let trustedDevice = try makeTrustedDevice(displayName: displayName, signingService: signingService)
        let service = LocalBridgeImportValidationService(
            snapshotExportService: exporter,
            capabilityManifest: .current(),
            signingService: signingService
        )
        return Fixture(
            snapshot: snapshot, exporter: exporter, signingService: signingService,
            trustedDevice: trustedDevice, service: service
        )
    }

    private func makeSnapshot(using exporter: LocalBridgeSnapshotExportService) throws -> SnapshotEnvelope {
        let container = try TestContainer.create()
        let context = ModelContext(container)
        _ = try TestDataFactory.createFullCutoverTestData(in: context)
        return try exporter.exportSnapshot(from: context)
    }

    private func snapshot(
        _ base: SnapshotEnvelope,
        withSchemaVersion schemaVersion: Int
    ) throws -> SnapshotEnvelope {
        let manifest = SnapshotManifest(
            snapshotID: base.manifest.snapshotID,
            canonicalEncodingVersion: base.manifest.canonicalEncodingVersion,
            snapshotSchemaVersion: schemaVersion,
            exportedAt: base.manifest.exportedAt,
            appModelSchemaVersion: base.manifest.appModelSchemaVersion,
            entityCounts: base.entityCounts,
            baseDatasetFingerprint: ""
        )
        return try SnapshotEnvelope(
            manifest: manifest,
            goals: base.goals,
            assets: base.assets,
            transactions: base.transactions,
            assetAllocations: base.assetAllocations,
            allocationHistories: base.allocationHistories,
            monthlyPlans: base.monthlyPlans,
            monthlyExecutionRecords: base.monthlyExecutionRecords,
            completedExecutions: base.completedExecutions,
            executionSnapshots: base.executionSnapshots,
            completionEvents: base.completionEvents
        ).withComputedFingerprint()
    }
}

@MainActor
private func makeTrustedDevice(
    displayName: String,
    signingService: Phase2BridgeSigningService
) throws -> TrustedBridgeDevice {
    let deviceID = UUID()
    let identity = try signingService.identity(for: deviceID.uuidString)
    return TrustedBridgeDevice(
        id: deviceID,
        displayName: displayName,
        fingerprint: identity.fingerprint,
        signingKeyID: identity.signingKeyID,
        publicKeyRepresentation: identity.publicKeyRepresentation,
        signingAlgorithm: identity.algorithm,
        addedAt: .now,
        lastSuccessfulSyncAt: nil,
        trustState: .active
    )
}
