import Foundation

// MARK: - View State

/// Unified state for any async view that loads data.
enum ViewState: Equatable {
    case idle
    case loading
    case loaded
    case degraded(String)
}

// MARK: - User-Facing Error

/// A user-friendly error description with recovery guidance.
struct UserFacingError: Equatable, Identifiable, Sendable {
    let id: UUID
    let title: String
    let message: String
    let recoverySuggestion: String?
    let isRetryable: Bool
    let category: ErrorCategory

    init(
        title: String,
        message: String,
        recoverySuggestion: String? = nil,
        isRetryable: Bool = false,
        category: ErrorCategory = .unknown
    ) {
        self.id = UUID()
        self.title = title
        self.message = message
        self.recoverySuggestion = recoverySuggestion
        self.isRetryable = isRetryable
        self.category = category
    }

    enum ErrorCategory: String, Sendable {
        case network
        case apiKey
        case dataCorruption
        case unknown
    }
}

enum PersistenceMutationErrorPresentation {
    private static let conflictingDraftRecovery =
        "Save or discard the other edits, then try again."

    static func message(
        for error: Error,
        fallback: String
    ) -> String {
        guard let persistenceError = error as? PersistenceMutationError,
              case .validationFailed = persistenceError else {
            return fallback
        }
        return persistenceError.localizedDescription
    }

    static func userFacingError(
        for error: Error,
        title: String,
        fallbackMessage: String,
        fallbackRecoverySuggestion: String
    ) -> UserFacingError {
        guard let persistenceError = error as? PersistenceMutationError,
              case .validationFailed = persistenceError else {
            return UserFacingError(
                title: title,
                message: fallbackMessage,
                recoverySuggestion: fallbackRecoverySuggestion,
                isRetryable: true,
                category: .dataCorruption
            )
        }

        return UserFacingError(
            title: title,
            message: persistenceError.localizedDescription,
            recoverySuggestion: conflictingDraftRecovery,
            isRetryable: true,
            category: .dataCorruption
        )
    }
}
