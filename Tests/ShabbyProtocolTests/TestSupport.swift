import Foundation
import ShabbyTouchpadDomain
@testable import ShabbyProtocol

enum TestCredentials {
    static let primaryKeyBase64 = "AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8="
    static let otherKeyBase64 = "Hx4dHBsaGRgXFhUUExIREA8ODQwLCgkIBwYFBAMCAQA="
    static let primaryID = try! KeyID("7a0c9e1b2d3f405162738495a6b7c8d9")
    static let primaryKey = decodedKey(primaryKeyBase64)
    static let primary = Credential(keyID: primaryID, key: primaryKey)

    static let otherID = try! KeyID("102132435465768798a9bacbdcedfe0f")
    static let otherKey = decodedKey(otherKeyBase64)
    static let other = Credential(keyID: otherID, key: otherKey)
    static let differentKey = try! PreSharedKey(bytes: Array(32...63))
    static let mismatched = Credential(keyID: primaryID, key: differentKey)

    static let fixedClientNonce = Data(repeating: 0x31, count: 32)
    static let fixedServerNonce = Data(repeating: 0x72, count: 32)

    private static func decodedKey(_ encoded: String) -> PreSharedKey {
        do {
            return try PreSharedKey(base64Encoded: encoded)
        } catch {
            fatalError("invalid fixed test key fixture")
        }
    }
}

final class SessionHarness {
    enum Direction {
        case clientToServer
        case serverToClient
    }

    let client: SecureSession
    let server: SecureSession
    private(set) var clientToServer = Data()
    private(set) var serverToClient = Data()
    private(set) var events: [(Direction, SessionEvent)] = []

    init(
        clientCredential: Credential = TestCredentials.primary,
        serverCredential: Credential = TestCredentials.primary,
        heartbeatInterval: Double = 1,
        livenessTimeout: Double = 5
    ) throws {
        client = try SecureSession(
            role: .client,
            credential: clientCredential,
            randomBytes: { count in Data(repeating: 0x31, count: count) },
            heartbeatInterval: heartbeatInterval,
            livenessTimeout: livenessTimeout
        )
        server = try SecureSession(
            role: .server,
            credential: serverCredential,
            randomBytes: { count in Data(repeating: 0x72, count: count) },
            heartbeatInterval: heartbeatInterval,
            livenessTimeout: livenessTimeout
        )
    }

    func start(at time: Double = 0) {
        accept(client.start(at: time), from: .clientToServer)
        accept(server.start(at: time), from: .serverToClient)
    }

    @discardableResult
    func pump(to direction: Direction, at time: Double = 0) -> Bool {
        switch direction {
        case .clientToServer:
            guard !clientToServer.isEmpty else { return false }
            let bytes = clientToServer
            clientToServer.removeAll(keepingCapacity: true)
            accept(server.receive(bytes, at: time), from: .serverToClient)
        case .serverToClient:
            guard !serverToClient.isEmpty else { return false }
            let bytes = serverToClient
            serverToClient.removeAll(keepingCapacity: true)
            accept(client.receive(bytes, at: time), from: .clientToServer)
        }
        return true
    }

    func settle(at time: Double = 0) {
        while pump(to: .clientToServer, at: time) || pump(to: .serverToClient, at: time) {}
    }

    func accept(_ output: SessionOutput, from direction: Direction) {
        for chunk in output.ciphertext {
            switch direction {
            case .clientToServer:
                clientToServer.append(chunk)
            case .serverToClient:
                serverToClient.append(chunk)
            }
        }
        events.append(contentsOf: output.events.map { (direction, $0) })
    }
}

final class RecordingPointerInjector: PointerInjecting {
    private let lock = NSLock()
    private var currentAvailability: PointerInjectionAvailability
    private var successfulMoves: [PointerPixelDelta] = []
    private var attemptedMoves: [PointerPixelDelta] = []
    private var injectionFailure: PointerInjectionFailure?
    private var injectionObserver: (() -> Void)?

    init(
        availability: PointerInjectionAvailability = .available,
        injectionFailure: PointerInjectionFailure? = nil
    ) {
        currentAvailability = availability
        self.injectionFailure = injectionFailure
    }

    var availability: PointerInjectionAvailability {
        lock.lock()
        defer { lock.unlock() }
        return currentAvailability
    }

    var moves: [PointerPixelDelta] {
        lock.lock()
        defer { lock.unlock() }
        return successfulMoves
    }

    var attempts: [PointerPixelDelta] {
        lock.lock()
        defer { lock.unlock() }
        return attemptedMoves
    }

    var onInjection: (() -> Void)? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return injectionObserver
        }
        set {
            lock.lock()
            injectionObserver = newValue
            lock.unlock()
        }
    }

    func setAvailability(_ availability: PointerInjectionAvailability) {
        lock.lock()
        currentAvailability = availability
        lock.unlock()
    }

    func setInjectionFailure(_ failure: PointerInjectionFailure?) {
        lock.lock()
        injectionFailure = failure
        lock.unlock()
    }

    func injectPointerMove(_ delta: PointerPixelDelta) throws {
        lock.lock()
        attemptedMoves.append(delta)
        let failure = injectionFailure
        if failure == nil {
            successfulMoves.append(delta)
        }
        let observer = injectionObserver
        lock.unlock()
        observer?()
        if let failure {
            throw failure
        }
    }
}
