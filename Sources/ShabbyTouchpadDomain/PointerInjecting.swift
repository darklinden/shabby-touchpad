import Foundation

public enum PointerInjectionFailure: Error, Equatable, Sendable {
    case permissionDenied
    case eventCreationFailed
    case systemRejected
    case unavailable(String)
}

public enum PointerInjectionAvailability: Equatable, Sendable {
    case available
    case unavailable(PointerInjectionFailure)

    public var failure: PointerInjectionFailure? {
        if case .unavailable(let failure) = self {
            return failure
        }
        return nil
    }
}

public protocol PointerInjecting: AnyObject {
    var availability: PointerInjectionAvailability { get }

    func injectPointerMove(_ delta: PointerPixelDelta) throws
    func injectLeftButtonDown(_ count: PointerClickCount) throws
    func injectLeftButtonUp(_ count: PointerClickCount) throws
    func injectRightButtonDown() throws
    func injectRightButtonUp() throws
    func injectScroll(_ delta: ScrollPixelDelta) throws
}
