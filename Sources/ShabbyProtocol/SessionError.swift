import Foundation

public enum SessionError: Error, Equatable, Sendable {
    case authenticationFailed
    case missingCredential(keyID: String?)
    case protocolMismatch
    case unauthenticatedApplicationData
    case integrityFailure
    case malformedFrame
    case unsupportedProtocolVersion(UInt8)
    case unexpectedMessage
    case replayedMessage
    case heartbeatMismatch
    case heartbeatTimeout
    case transportClosed
    case internalFailure
}

public enum SessionRole: Sendable, Equatable {
    case client
    case server
}
