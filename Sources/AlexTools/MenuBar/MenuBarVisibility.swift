import AppKit
import Darwin

@MainActor
final class MenuBarVisibility {
    private static let framework = "/System/Library/PrivateFrameworks/MenuBarClientCore.framework/MenuBarClientCore"
    private static let configurationSelector = NSSelectorFromString("initWithAllowedSystemItems:allowedBundleIdentifiers:")
    private static let activateSelector = NSSelectorFromString("activateWithConfiguration:completionHandler:")
    private static let invalidateSelector = NSSelectorFromString("invalidate")

    private let assertionType: NSObject.Type?
    private let configurationType: NSObject.Type?
    private var active: NSObject?
    private var applied: Set<String>?
    private var pending: NSObject?
    private(set) var requested: Set<String>?

    init() {
        guard #available(macOS 27, *), dlopen(Self.framework, RTLD_LAZY | RTLD_LOCAL) != nil,
              let assertion = NSClassFromString("MBAssessmentModeAssertion") as? NSObject.Type,
              let configuration = NSClassFromString("MBAssessmentModeConfiguration") as? NSObject.Type,
              assertion.instancesRespond(to: Self.activateSelector), assertion.instancesRespond(to: Self.invalidateSelector),
              configuration.instancesRespond(to: Self.configurationSelector) else {
            assertionType = nil
            configurationType = nil
            return
        }
        assertionType = assertion
        configurationType = configuration
    }

    var available: Bool { assertionType != nil }

    func apply(allowing bundles: Set<String>, completion: @escaping (String?) -> Void) {
        guard bundles != requested, let assertionType, let configurationType else { return }
        // Only app icons are managed. Leave every system control and indicator allowed.
        let systemItems = (0..<256).map { NSNumber(value: $0) } as NSArray
        guard let allocated = (configurationType as AnyObject).perform(NSSelectorFromString("alloc"))?.takeUnretainedValue(),
              let configuration = allocated.perform(Self.configurationSelector, with: systemItems,
                                                     with: bundles.sorted() as NSArray)?.takeRetainedValue() else {
            completion("macOS не приняла настройки видимости.")
            return
        }
        pending?.perform(Self.invalidateSelector)
        let assertion = assertionType.init()
        pending = assertion
        requested = bundles
        let callback: @convention(block) (NSError?) -> Void = { [weak self, weak assertion] error in
            DispatchQueue.main.async {
                guard let self, let assertion, self.pending === assertion else { return }
                self.pending = nil
                if let error {
                    assertion.perform(Self.invalidateSelector)
                    self.requested = self.applied
                    completion(error.localizedDescription)
                } else {
                    self.active?.perform(Self.invalidateSelector)
                    self.active = assertion
                    self.applied = bundles
                    completion(nil)
                }
            }
        }
        assertion.perform(Self.activateSelector, with: configuration, with: callback as AnyObject)
    }

    func restore() {
        pending?.perform(Self.invalidateSelector)
        active?.perform(Self.invalidateSelector)
        pending = nil
        active = nil
        applied = nil
        requested = nil
    }
}
