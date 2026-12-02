import Foundation
import Combine

/// A view model that tracks data loading and can retry a failed operation.
@MainActor
protocol ErrorAwareViewModel: ObservableObject {
    /// The current data-loading state.
    var viewState: ViewState { get set }

    /// When data was last successfully loaded. Nil if never loaded.
    var lastSuccessfulLoad: Date? { get }

    /// Retry the last failed operation.
    func retry() async
}
