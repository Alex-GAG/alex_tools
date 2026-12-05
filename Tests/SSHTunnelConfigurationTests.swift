import Foundation

@main
struct SSHTunnelConfigurationTests {
    static func main() throws {
        let profile = try SSHTunnelProfile(alias: "  work-db\n")
        precondition(profile.alias == "work-db" && !profile.enabled)
        precondition((try? SSHTunnelProfile(alias: "-oProxyCommand=x")) == nil)

        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: home) }
        try """
        alias work-db='AUTOSSH_PIDFILE=~/.tunnel.pid AUTOSSH_LOGFILE=~/.tunnel.log /opt/homebrew/bin/autossh -M 0 -f -N db-server'
        alias web-ssh='ssh -f -N -L 48080:127.0.0.1:8080 -i "/my keys/example" example'
        alias invalid='ssh db-server; touch sentinel'
        """.write(to: home.appendingPathComponent(".zshrc"), atomically: true, encoding: .utf8)
        let configured = try SSHTunnelCommand.arguments(for: "configured-host", in: home)
        precondition(configured == ["configured-host"])
        let autossh = try SSHTunnelCommand.arguments(for: "work-db", in: home)
        precondition(autossh == ["db-server"])
        let forward = try SSHTunnelCommand.arguments(for: "web-ssh", in: home)
        precondition(forward == ["-L", "48080:127.0.0.1:8080", "-i", "/my keys/example", "example"])
        precondition((try? SSHTunnelCommand.arguments(for: "invalid", in: home)) == nil)

        precondition(SSHTunnelCommand.hasForwarding("localforward 48080 [127.0.0.1]:8080"))
        precondition(SSHTunnelCommand.hasForwarding("remoteforward 18180 [127.0.0.1]:8080"))
        precondition(SSHTunnelCommand.hasForwarding("dynamicforward 1080"))
        precondition(!SSHTunnelCommand.hasForwarding("localforward 1080 target\nclearallforwardings yes"))
        precondition(!SSHTunnelCommand.hasForwarding("hostname example.invalid"))
        print("PASS SSH aliases, non-background arguments, forwarding validation and disabled defaults")
    }
}
