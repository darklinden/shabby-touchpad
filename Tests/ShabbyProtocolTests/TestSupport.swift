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

enum RecordedPointerInjection: Equatable, Sendable {
    case move(PointerPixelDelta)
    case leftButtonDown(PointerClickCount)
    case leftButtonUp(PointerClickCount)
    case rightButtonDown
    case rightButtonUp
    case scroll(ScrollPixelDelta)
}

final class RecordingPointerInjector: PointerInjecting {
    private let lock = NSLock()
    private var currentAvailability: PointerInjectionAvailability
    private var successfulMoves: [PointerPixelDelta] = []
    private var attemptedMoves: [PointerPixelDelta] = []
    private var successfulCommands: [RecordedPointerInjection] = []
    private var attemptedCommands: [RecordedPointerInjection] = []
    private var injectionFailure: PointerInjectionFailure?
    private var temporaryFailure: PointerInjectionFailure?
    private var leftButtonUpFailure: PointerInjectionFailure?
    private var remainingSuccessesBeforeFailure = 0
    private var remainingTemporaryFailures = 0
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

    var commands: [RecordedPointerInjection] {
        lock.lock()
        defer { lock.unlock() }
        return successfulCommands
    }

    var attemptedCommandList: [RecordedPointerInjection] {
        lock.lock()
        defer { lock.unlock() }
        return attemptedCommands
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

    func failInjections(
        after successes: Int,
        count: Int,
        with failure: PointerInjectionFailure
    ) {
        lock.lock()
        remainingSuccessesBeforeFailure = successes
        remainingTemporaryFailures = count
        temporaryFailure = count > 0 ? failure : nil
        lock.unlock()
    }

    func failLeftButtonUp(_ failure: PointerInjectionFailure?) {
        lock.lock()
        leftButtonUpFailure = failure
        lock.unlock()
    }

    func injectPointerMove(_ delta: PointerPixelDelta) throws {
        try record(.move(delta))
    }

    func injectLeftButtonDown(_ count: PointerClickCount) throws {
        try record(.leftButtonDown(count))
    }

    func injectLeftButtonUp(_ count: PointerClickCount) throws {
        try record(.leftButtonUp(count))
    }

    func injectRightButtonDown() throws {
        try record(.rightButtonDown)
    }

    func injectRightButtonUp() throws {
        try record(.rightButtonUp)
    }

    func injectScroll(_ delta: ScrollPixelDelta) throws {
        guard !delta.isZero else {
            return
        }
        try record(.scroll(delta))
    }

    private func record(_ command: RecordedPointerInjection) throws {
        lock.lock()
        attemptedCommands.append(command)
        if case .move(let delta) = command {
            attemptedMoves.append(delta)
        }
        var failure = injectionFailure
        if failure == nil, case .leftButtonUp = command, let leftButtonUpFailure {
            failure = leftButtonUpFailure
        }
        if failure == nil, remainingTemporaryFailures > 0, let temporaryFailure {
            if remainingSuccessesBeforeFailure > 0 {
                remainingSuccessesBeforeFailure -= 1
            } else {
                failure = temporaryFailure
                remainingTemporaryFailures -= 1
                if remainingTemporaryFailures == 0 {
                    self.temporaryFailure = nil
                }
            }
        }
        if failure == nil {
            successfulCommands.append(command)
            if case .move(let delta) = command {
                successfulMoves.append(delta)
            }
        }
        let observer = injectionObserver
        lock.unlock()
        observer?()
        if let failure {
            throw failure
        }
    }
}

final class ManualSessionTransport: SessionTransport {
    private let lock = NSLock()
    private var callbackQueue: DispatchQueue?
    private var stateHandler: ((SessionTransportState) -> Void)?
    private var receiveHandler: ((Data?, Bool, Error?) -> Void)?
    private var bufferedInbound: [Data] = []
    private var queuedOutbound: [Data] = []
    private var pendingSendCompletions: [(Error?) -> Void] = []
    private var automaticCompletion = true
    private var cancelled = false

    var automaticallyCompletesSends: Bool {
        get {
            lock.lock()
            defer { lock.unlock() }
            return automaticCompletion
        }
        set {
            lock.lock()
            automaticCompletion = newValue
            lock.unlock()
        }
    }

    var queuedSendCompletionCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return pendingSendCompletions.count
    }

    func start(
        queue: DispatchQueue,
        stateUpdate: @escaping (SessionTransportState) -> Void
    ) {
        lock.lock()
        callbackQueue = queue
        stateHandler = stateUpdate
        lock.unlock()
        queue.async { stateUpdate(.ready) }
    }

    func send(_ data: Data, completion: @escaping (Error?) -> Void) {
        lock.lock()
        guard !cancelled else {
            lock.unlock()
            return
        }
        queuedOutbound.append(data)
        let queue = callbackQueue
        if automaticCompletion {
            lock.unlock()
            queue?.async { completion(nil) }
        } else {
            pendingSendCompletions.append(completion)
            lock.unlock()
        }
    }

    func receive(
        minimumIncompleteLength: Int,
        maximumLength: Int,
        completion: @escaping (Data?, Bool, Error?) -> Void
    ) {
        var immediate: (DispatchQueue, Data)?
        lock.lock()
        if !cancelled {
            if bufferedInbound.isEmpty {
                receiveHandler = completion
            } else if let queue = callbackQueue {
                immediate = (queue, bufferedInbound.removeFirst())
            }
        }
        lock.unlock()
        if let immediate {
            immediate.0.async {
                completion(immediate.1, false, nil)
            }
        }
    }

    func cancel() {
        lock.lock()
        cancelled = true
        stateHandler = nil
        receiveHandler = nil
        bufferedInbound.removeAll(keepingCapacity: true)
        pendingSendCompletions.removeAll(keepingCapacity: true)
        lock.unlock()
    }

    func takeOutbound() -> [Data] {
        lock.lock()
        defer { lock.unlock() }
        let chunks = queuedOutbound
        queuedOutbound.removeAll(keepingCapacity: true)
        return chunks
    }

    func deliverInbound(_ data: Data) {
        var delivery: (DispatchQueue, (Data?, Bool, Error?) -> Void)?
        lock.lock()
        guard !cancelled, let queue = callbackQueue else {
            lock.unlock()
            return
        }
        if let handler = receiveHandler {
            receiveHandler = nil
            delivery = (queue, handler)
        } else {
            bufferedInbound.append(data)
        }
        lock.unlock()
        if let delivery {
            delivery.0.async {
                delivery.1(data, false, nil)
            }
        }
    }

    func completeNextSend(error: Error? = nil) {
        var completion: ((Error?) -> Void)?
        var queue: DispatchQueue?
        lock.lock()
        if !pendingSendCompletions.isEmpty {
            completion = pendingSendCompletions.removeFirst()
            queue = callbackQueue
        }
        lock.unlock()
        guard let completion, let queue else { return }
        queue.async { completion(error) }
    }

    func enableAutomaticSendCompletion() {
        var completions: [(Error?) -> Void] = []
        var queue: DispatchQueue?
        lock.lock()
        automaticCompletion = true
        completions = pendingSendCompletions
        pendingSendCompletions.removeAll(keepingCapacity: true)
        queue = callbackQueue
        lock.unlock()
        guard let queue else { return }
        for completion in completions {
            queue.async { completion(nil) }
        }
    }

    func emitFailure() {
        var handler: ((SessionTransportState) -> Void)?
        var queue: DispatchQueue?
        lock.lock()
        handler = stateHandler
        queue = callbackQueue
        lock.unlock()
        queue?.async { handler?(.failed) }
    }
}
