//
//  ContactsAuthorization.swift
//  MacBridgeKit · MacBridge
//
//  TCC authorization for Contacts.
//
//  Copyright © 2026 Todd Dube. Licensed under the MIT License; see LICENSE.
//

import Contacts
import Foundation

/// TCC authorization for Contacts, the counterpart of ``EventKitAuthorization``.
public enum ContactsAuthorization {

    /// The current grant for this process. Never prompts.
    public static func status() -> AccessStatus {
        switch CNContactStore.authorizationStatus(for: .contacts) {
        case .notDetermined: return .notDetermined
        case .restricted: return .restricted
        case .denied: return .denied
        case .authorized: return .granted
        @unknown default: return .unknown
        }
    }

    /// Ask for access if macOS hasn't decided yet, then throw unless it is held.
    ///
    /// - Parameter timeout: how long to wait for an answer, so a prompt that can't
    ///   appear doesn't hold a client forever; nil waits as long as it takes.
    public static func ensureAccess(
        timeout: TimeInterval? = EventKitAuthorization.requestTimeout
    ) async throws {
        var underlying: String?
        if status() == .notDetermined {
            BridgeLog.info("requesting Contacts access", category: .permissions)
            let request = await inFlight.request()
            do {
                let answer: Bool?
                if let timeout {
                    answer = try await Timeout.run(seconds: timeout) { try await request.value }
                } else {
                    answer = try await request.value
                }
                guard let granted = answer else {
                    let seconds = Int(timeout ?? 0)
                    BridgeLog.error("Contacts access request unanswered after \(seconds)s", category: .permissions)
                    throw MacBridgeError.accessPending(domain: .contacts, seconds: seconds)
                }
                // The request's own answer: the status can lag just behind it.
                if granted { return }
            } catch let error as MacBridgeError {
                throw error
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // Contacts reports a refusal as a thrown error rather than `false`.
                underlying = error.localizedDescription
            }
        }
        let current = status()
        guard current == .granted else {
            throw MacBridgeError.accessDenied(domain: .contacts, status: current.label, underlying: underlying)
        }
    }

    private static let inFlight = PendingRequest()

    /// One prompt at a time: calls made while it is up wait on the same request.
    private actor PendingRequest {
        private var task: Task<Bool, Error>?

        func request() -> Task<Bool, Error> {
            if let task { return task }
            let task = Task {
                defer { self.task = nil }
                return try await CNContactStore().requestAccess(for: .contacts)
            }
            self.task = task
            return task
        }
    }
}
