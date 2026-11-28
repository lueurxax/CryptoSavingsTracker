import SwiftUI

struct BridgeImportReviewView: View {
    @Environment(\.colorScheme) private var colorScheme
    @ObservedObject var controller: LocalBridgeSyncController

    private var status: BridgeImportReviewStatus {
        controller.importReviewStatus
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DesignSystemLayout.contentInset) {
                reviewSummary
                if let review = status.reviewSummaryDTO {
                    validationCard(review)
                    concreteDiffs(review)
                    operatorActions(hasPackage: true)
                    signedPackage(review)
                    if !review.entityDeltas.isEmpty {
                        entityDeltas(review)
                    }
                } else {
                    operatorActions(hasPackage: false)
                    reviewCard("Signed Package") {
                        Text("No signed package is currently loaded for review.")
                            .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                    }
                    .accessibilityIdentifier("localBridge.importReview.noPackage")
                }

                reviewCard("Phase 2A Scope") {
                    Text("""
                        This operator surface validates a signed package artifact loaded from local file transport \
                        and applies it to the sync runtime only after explicit approval.
                        """)
                        .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                        .accessibilityIdentifier("localBridge.importReview.scope")
                }
            }
            .frame(maxWidth: 760)
            .padding(DesignSystemLayout.contentInset)
            .frame(maxWidth: .infinity)
        }
        .background(DesignSystemColors.canvas(colorScheme))
        .navigationTitle("Import Review")
    }

    private var reviewSummary: some View {
        reviewCard("Review Summary") {
            Text(status.summary)
                .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                .accessibilityIdentifier("localBridge.importReview.summary")

            LabeledContent("Operator Decision") {
                Text(status.operatorDecision.displayTitle)
                    .foregroundStyle(operatorDecisionColor)
            }
            .accessibilityIdentifier("localBridge.importReview.operatorDecision")
            .accessibilityValue(status.operatorDecision.displayTitle)
        }
    }

    private func validationCard(_ review: BridgeImportReviewSummaryDTO) -> some View {
        reviewCard("Validation & Drift") {
            LabeledContent("Validation") {
                Text(review.validationStatus.displayTitle)
                    .foregroundStyle(validationColor(review.validationStatus))
            }
            .accessibilityIdentifier("localBridge.importReview.validation")
            .accessibilityValue(review.validationStatus.displayTitle)

            LabeledContent("Drift") {
                Text(review.driftStatus.displayTitle)
                    .foregroundStyle(driftColor(review.driftStatus))
            }
            .accessibilityIdentifier("localBridge.importReview.drift")
            .accessibilityValue(review.driftStatus.displayTitle)

            ForEach(review.warnings, id: \.self) { warning in
                Label(warning, systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                    .foregroundStyle(DesignSystemColors.warning(colorScheme))
            }

            ForEach(review.blockingIssues, id: \.self) { issue in
                Label(issue, systemImage: "exclamationmark.circle")
                    .font(.footnote)
                    .foregroundStyle(DesignSystemColors.error(colorScheme))
            }
        }
    }

    private func concreteDiffs(_ review: BridgeImportReviewSummaryDTO) -> some View {
        reviewCard("Concrete Diffs") {
            ForEach(review.concreteDiffs) { diff in
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Text(diff.title)
                            .font(.subheadline.weight(.semibold))
                        Spacer(minLength: 0)
                        Text(diff.changeKind.displayTitle)
                            .font(.caption)
                            .foregroundStyle(changeKindColor(diff.changeKind))
                    }
                    if let beforeSummary = diff.beforeSummary {
                        Text("Before: \(beforeSummary)")
                            .font(.caption)
                            .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                    }
                    if let afterSummary = diff.afterSummary {
                        Text("After: \(afterSummary)")
                            .font(.caption)
                            .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("localBridge.importReview.concreteDiffs")
    }

    private func operatorActions(hasPackage: Bool) -> some View {
        reviewCard("Operator Actions") {
            Button("Approve & Apply to Sync Runtime") {
                controller.markImportDecision(.approved)
            }
            .buttonStyle(DesignSystemPrimaryButtonStyle(expands: false))
            .disabled(!hasPackage || !status.blockingIssues.isEmpty)
            .accessibilityIdentifier("localBridge.importReview.approve")

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    secondaryActions
                }
                VStack(alignment: .leading, spacing: 8) {
                    secondaryActions
                }
            }
            .disabled(!hasPackage)

            if hasPackage, let applyBlockingReason {
                Text(applyBlockingReason)
                    .font(.footnote)
                    .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                    .accessibilityIdentifier("localBridge.importReview.applyHint")
            }
        }
    }

    @ViewBuilder
    private var secondaryActions: some View {
        Button("Reject") {
            controller.markImportDecision(.rejected)
        }
        .designSystemSecondaryButton()
        .accessibilityIdentifier("localBridge.importReview.reject")

        Button("Reset to Pending") {
            controller.markImportDecision(.awaitingDecision)
        }
        .designSystemSecondaryButton()
        .accessibilityIdentifier("localBridge.importReview.resetPending")
    }

    private func signedPackage(_ review: BridgeImportReviewSummaryDTO) -> some View {
        reviewCard("Signed Package") {
            LabeledContent("Package ID") {
                identifierValue(title: "Package ID", value: review.package.packageID)
            }
            .accessibilityIdentifier("localBridge.importReview.packageID")

            LabeledContent("Source Device") {
                Text(review.package.sourceDeviceName)
            }
            .accessibilityIdentifier("localBridge.importReview.sourceDevice")

            LabeledContent("Source Fingerprint") {
                identifierValue(title: "Source Fingerprint", value: review.package.sourceDeviceFingerprint)
            }
            .accessibilityIdentifier("localBridge.importReview.sourceFingerprint")

            LabeledContent("Canonical Encoding") {
                Text(review.package.canonicalEncodingVersion)
            }
            .accessibilityIdentifier("localBridge.importReview.encoding")

            LabeledContent("Produced At") {
                Text(review.package.producedAt.formatted(date: .abbreviated, time: .shortened))
            }
            .accessibilityIdentifier("localBridge.importReview.producedAt")

            LabeledContent("Expires At") {
                Text(review.package.expiresAt.formatted(date: .abbreviated, time: .shortened))
            }
            .accessibilityIdentifier("localBridge.importReview.expiresAt")

            LabeledContent("Payload Size") {
                Text(ByteCountFormatter.string(fromByteCount: review.package.payloadBytes, countStyle: .file))
            }
            .accessibilityIdentifier("localBridge.importReview.payloadBytes")

            LabeledContent("Digest Prefix") {
                Text(review.package.digestHexPrefix)
                    .font(.caption.monospaced())
            }
            .accessibilityIdentifier("localBridge.importReview.digestPrefix")

            LabeledContent("Signature") {
                Text(review.package.signatureStatus.displayTitle)
                    .foregroundStyle(signatureColor(review.package.signatureStatus))
            }
            .accessibilityIdentifier("localBridge.importReview.signature")

            LabeledContent("Trust") {
                Text(review.package.trustStatus.displayTitle)
                    .foregroundStyle(trustColor(review.package.trustStatus))
            }
            .accessibilityIdentifier("localBridge.importReview.trust")
        }
    }

    private func identifierValue(title: String, value: String) -> some View {
        let metadata = LocalBridgeIdentifierPresentation.metadata(title: title, value: value)
        return Text(value)
            .font(.caption.monospaced())
            .multilineTextAlignment(.trailing)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityLabel(metadata.label)
            .accessibilityValue(metadata.value)
            .accessibilityHint(metadata.hint)
    }

    private func entityDeltas(_ review: BridgeImportReviewSummaryDTO) -> some View {
        reviewCard("Entity Deltas") {
            ForEach(review.entityDeltas, id: \.entityName) { delta in
                VStack(alignment: .leading, spacing: 4) {
                    Text(delta.entityName)
                        .font(.subheadline.weight(.semibold))
                    Text("Incoming: \(delta.incomingCount) • Existing: \(delta.existingCount) • Changed: \(delta.changedCount)")
                        .font(.caption)
                        .foregroundStyle(DesignSystemColors.secondaryText(colorScheme))
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("localBridge.importReview.entityDeltas")
    }

    private func reviewCard<Content: View>(
        _ title: LocalizedStringKey, @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            content()
        }
        .foregroundStyle(DesignSystemColors.primaryText(colorScheme))
        .designSystemCard(.groupedFields)
    }

    private var operatorDecisionColor: Color {
        switch status.operatorDecision {
        case .notRequired:
            return DesignSystemColors.secondaryText(colorScheme)
        case .awaitingDecision:
            return DesignSystemColors.warning(colorScheme)
        case .approved:
            return DesignSystemColors.success(colorScheme)
        case .rejected:
            return DesignSystemColors.error(colorScheme)
        }
    }

    private func signatureColor(_ status: BridgeImportSignatureStatus) -> Color {
        switch status {
        case .notVerified:
            return DesignSystemColors.warning(colorScheme)
        case .valid:
            return DesignSystemColors.success(colorScheme)
        case .invalid, .signerUntrusted:
            return DesignSystemColors.error(colorScheme)
        }
    }

    private func validationColor(_ status: BridgeImportValidationStatus) -> Color {
        switch status {
        case .notRun:
            return DesignSystemColors.secondaryText(colorScheme)
        case .passed:
            return DesignSystemColors.success(colorScheme)
        case .warnings:
            return DesignSystemColors.warning(colorScheme)
        case .failed:
            return DesignSystemColors.error(colorScheme)
        }
    }

    private func trustColor(_ status: BridgeImportTrustStatus) -> Color {
        switch status {
        case .activeTrusted:
            return DesignSystemColors.success(colorScheme)
        case .signerUntrusted, .trustRevoked:
            return DesignSystemColors.error(colorScheme)
        }
    }

    private func driftColor(_ status: BridgeImportDriftStatus) -> Color {
        switch status {
        case .unknown:
            return DesignSystemColors.secondaryText(colorScheme)
        case .none:
            return DesignSystemColors.success(colorScheme)
        case .additiveOnly:
            return DesignSystemColors.warning(colorScheme)
        case .conflicting, .destructive:
            return DesignSystemColors.error(colorScheme)
        }
    }

    private func changeKindColor(_ changeKind: BridgeImportChangeKind) -> Color {
        switch changeKind {
        case .added:
            return DesignSystemColors.success(colorScheme)
        case .updated:
            return DesignSystemColors.warning(colorScheme)
        case .deleted:
            return DesignSystemColors.error(colorScheme)
        }
    }

    private var applyBlockingReason: String? {
        guard let review = status.reviewSummaryDTO else {
            return "Load a signed bridge package from Files before operator review can apply anything."
        }
        if !status.blockingIssues.isEmpty {
            return "Apply stays disabled until all blocking validation issues are resolved."
        }
        switch review.package.signatureStatus {
        case .valid:
            return "Apply targets the authoritative sync runtime and requires explicit operator approval."
        case .notVerified:
            return "Apply stays disabled until the package signature is verified."
        case .invalid:
            return "Apply stays disabled because the package signature is invalid."
        case .signerUntrusted:
            return "Apply stays disabled because the package signer is not trusted on this install."
        }
    }
}
