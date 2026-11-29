#if REVOLUT_SANDBOX
import Foundation

/// A grant belongs to one local mutation. All guards in the synchronous preflight must
/// succeed before its caller changes SwiftData. No other window or legacy caller can use it.
@MainActor
enum RevolutMutationAdmission {
    private struct Required: Error {
        let command: RevolutCommand
        let intent: Data
    }

    private final class Pass {
        let grants: Set<Data>
        var active = true

        init(_ grants: Set<Data>) { self.grants = grants }
    }

    @TaskLocal private static var current: Pass?

    nonisolated static func intent(_ command: RevolutCommand) throws -> Data {
        var intent = command
        intent.operationID = nil
        return try RevolutTransport.encode(intent)
    }

    static func require(_ command: RevolutCommand) throws {
        guard let current, current.active else { throw RevolutClientError.restricted }
        let key = try intent(command)
        guard current.grants.contains(key) else { throw Required(command: command, intent: key) }
    }

    static func perform<Value>(validate: () throws -> Void, admit: (RevolutCommand) async throws -> Void,
                               operation: () throws -> Value) async throws -> Value {
        var confirmed = Set<Data>()
        while true {
            try Task.checkCancellation()
            if !confirmed.isEmpty { try validate() }
            let pass = Pass(confirmed)
            do {
                return try $current.withValue(pass) {
                    // An unstructured child task may inherit task-local values. Its later use cannot outlive this transaction.
                    defer { pass.active = false }
                    return try operation()
                }
            } catch let missing as Required {
                try validate()
                try await admit(missing.command)
                try Task.checkCancellation()
                try validate()
                guard confirmed.insert(missing.intent).inserted else { throw RevolutClientError.outdated }
            }
        }
    }
}
#endif
