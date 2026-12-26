import Foundation
import CTLSCore

final class TLSConnection {
    private var handle: OpaquePointer?
    private let credentials: [Credential]
    private(set) var diagnostic = ""

    init(role: SessionRole, credentials: [Credential]) throws {
        guard !credentials.isEmpty, role == .server || credentials.count == 1 else {
            throw SessionError.internalFailure
        }
        var identities: [UInt8] = []
        var keys: [UInt8] = []
        identities.reserveCapacity(credentials.count * 32)
        keys.reserveCapacity(credentials.count * PreSharedKey.byteCount)
        for credential in credentials {
            let identity = Array(credential.keyID.rawValue.utf8)
            guard identity.count == 32 else {
                throw SessionError.internalFailure
            }
            identities.append(contentsOf: identity)
            credential.key.withUnsafeBytes { rawPSK in
                keys.append(contentsOf: rawPSK.bindMemory(to: UInt8.self))
            }
        }
        defer {
            keys.withUnsafeMutableBytes { raw in
                raw.initializeMemory(as: UInt8.self, repeating: 0)
            }
        }
        let created = identities.withUnsafeBufferPointer { identityBuffer in
            keys.withUnsafeBufferPointer { keyBuffer in
                ctls_conn_new_multi(
                    role == .server ? 1 : 0,
                    identityBuffer.baseAddress,
                    keyBuffer.baseAddress,
                    credentials.count
                )
            }
        }
        guard let created else {
            throw SessionError.internalFailure
        }
        self.credentials = credentials
        handle = created
    }

    deinit {
        if let handle {
            ctls_conn_free(handle)
        }
    }

    var isHandshakeComplete: Bool {
        guard let handle else { return false }
        return ctls_handshake_complete(handle) != 0
    }

    var cipherName: String {
        guard let handle, let name = ctls_cipher_name(handle) else { return "" }
        return String(cString: name)
    }

    var selectedCredentialKeyID: KeyID? {
        guard let handle else { return nil }
        let index = Int(ctls_selected_credential_index(handle))
        guard credentials.indices.contains(index) else { return nil }
        return credentials[index].keyID
    }

    func feed(_ data: Data) throws {
        guard let handle else { throw SessionError.internalFailure }
        guard !data.isEmpty else { return }
        let result = data.withUnsafeBytes { raw -> ctls_result in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else {
                return CTLS_OK
            }
            return ctls_feed(handle, base, raw.count)
        }
        if result == CTLS_FAILED {
            throw mapFailure(evidenceIsPostHandshake: isHandshakeComplete)
        }
    }

    func handshake() throws -> Bool {
        guard let handle else { throw SessionError.internalFailure }
        if ctls_handshake_complete(handle) != 0 {
            return true
        }
        let result = ctls_handshake(handle)
        if result == CTLS_OK {
            return true
        }
        if result == CTLS_WANT_READ || result == CTLS_WANT_WRITE {
            return false
        }
        throw mapFailure(evidenceIsPostHandshake: false)
    }

    func writePlaintext(_ data: Data) throws {
        guard let handle else { throw SessionError.internalFailure }
        guard !data.isEmpty else { return }
        let result = data.withUnsafeBytes { raw -> ctls_result in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress else {
                return CTLS_OK
            }
            return ctls_write(handle, base, raw.count)
        }
        if result != CTLS_OK {
            throw mapFailure(evidenceIsPostHandshake: true)
        }
    }

    func readPlaintext() throws -> Data? {
        guard let handle else { throw SessionError.internalFailure }
        var buffer = [UInt8](repeating: 0, count: 4096)
        var length = 0
        let result = buffer.withUnsafeMutableBufferPointer { bytes -> ctls_result in
            ctls_read(handle, bytes.baseAddress, bytes.count, &length)
        }
        if result == CTLS_OK {
            return length > 0 ? Data(buffer[0..<length]) : nil
        }
        if result == CTLS_WANT_READ || result == CTLS_WANT_WRITE {
            return nil
        }
        if result == CTLS_CLOSED {
            throw SessionError.transportClosed
        }
        throw mapFailure(evidenceIsPostHandshake: true)
    }

    func drainOutbound() -> [Data] {
        guard let handle else { return [] }
        var chunks: [Data] = []
        var buffer = [UInt8](repeating: 0, count: 16_384)
        while ctls_pending(handle) > 0 {
            var length = 0
            let result = buffer.withUnsafeMutableBufferPointer { bytes -> ctls_result in
                ctls_drain(handle, bytes.baseAddress, bytes.count, &length)
            }
            guard result == CTLS_OK, length > 0 else { break }
            chunks.append(Data(buffer[0..<length]))
        }
        return chunks
    }

    private func mapFailure(evidenceIsPostHandshake: Bool) -> SessionError {
        guard let handle else { return .internalFailure }
        if let detail = ctls_error_detail(handle) {
            diagnostic = String(cString: detail)
        }
        let kind = ctls_error_kind_code(handle)
        if evidenceIsPostHandshake {
            return kind == Int32(CTLS_ERROR_INTEGRITY.rawValue) ? .integrityFailure : .unexpectedMessage
        }
        switch kind {
        case Int32(CTLS_ERROR_AUTHENTICATION.rawValue):
            return .authenticationFailed
        case Int32(CTLS_ERROR_INTEGRITY.rawValue):
            return .integrityFailure
        case Int32(CTLS_ERROR_PROTOCOL.rawValue):
            return .protocolMismatch
        default:
            return .internalFailure
        }
    }
}
