import Darwin

@main
struct LocalNetworkTests {
    @MainActor
    static func main() {
        guard #available(macOS 15.0, *) else {
            let access = LocalNetworkAccess(check: { .denied })
            access.refresh()
            expect(access.status == .granted)
            return
        }

        var result: LocalNetworkStatus = .unavailable
        let access = LocalNetworkAccess(check: { result })
        var observed: [LocalNetworkStatus] = []
        access.statusChanged = { observed.append($0) }

        expect(access.status == .checking)
        access.refresh()
        expect(access.status == .unavailable)
        result = .denied
        access.refresh()
        expect(access.status == .denied)
        result = .granted
        access.refresh()
        expect(access.status == .granted)
        result = .unavailable
        access.refresh()
        expect(access.status == .granted)
        result = .denied
        access.refresh()
        expect(access.status == .denied)
        access.refresh()
        result = .granted
        access.refresh()
        expect(observed == [.unavailable, .denied, .granted, .denied, .granted])
        print("PASS local network startup, grant, revocation, recovery, and temporary network loss")
    }

    private static func expect(_ condition: @autoclosure () -> Bool, line: UInt = #line) {
        guard condition() else {
            print("FAIL: unexpected local network status at line \(line)")
            exit(EXIT_FAILURE)
        }
    }
}
