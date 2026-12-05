import Foundation

struct SSHTunnelProfile: Identifiable, Codable, Equatable {
    let id: UUID
    let alias: String
    var enabled: Bool

    init(alias: String) throws {
        let name = alias.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !name.hasPrefix("-"),
              name.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) ||
                  (97...122).contains($0) || [45, 46, 95].contains($0) }) else {
            throw SSHTunnelError.invalidName
        }
        id = UUID()
        self.alias = name
        enabled = false
    }
}

enum SSHTunnelError: LocalizedError {
    case invalidName, duplicate, unsupportedAlias, noForwarding

    var errorDescription: String? {
        switch self {
        case .invalidName: "Введи имя SSH-алиаса. Допустимы буквы латиницей, цифры, точка, дефис и подчёркивание."
        case .duplicate: "Туннель с таким именем уже добавлен."
        case .unsupportedAlias: "Алиас должен запускать один ssh или autossh с пробросом портов."
        case .noForwarding: "У алиаса нет проброса портов. Проверь LocalForward, RemoteForward или DynamicForward."
        }
    }
}

enum SSHTunnelCommand {
    static func arguments(for alias: String, in home: URL = FileManager.default.homeDirectoryForCurrentUser) throws -> [String] {
        let files = [".zshenv", ".zprofile", ".aliases", ".zsh_aliases", ".zshrc", ".zlogin"]
        var definition: String?
        for file in files {
            guard let contents = try? String(contentsOf: home.appendingPathComponent(file), encoding: .utf8) else { continue }
            for line in contents.split(whereSeparator: \.isNewline) {
                let text = line.drop(while: \.isWhitespace)
                guard text.hasPrefix("alias "), let tokens = try? words(text), tokens.first == "alias" else { continue }
                if let match = tokens.dropFirst().last(where: { $0.hasPrefix(alias + "=") }) {
                    definition = String(match.dropFirst(alias.count + 1))
                }
            }
        }
        guard let definition else { return [alias] }
        return try shellAliasArguments(definition)
    }

    static func shellAliasArguments(_ value: String) throws -> [String] {
        var tokens = ArraySlice(try words(value))
        while let token = tokens.first,
              token == "command" || token == "env" || (token.hasPrefix("AUTOSSH_") && token.contains("=")) {
            tokens.removeFirst()
        }
        guard let executable = tokens.popFirst()?.split(separator: "/").last,
              executable == "ssh" || executable == "autossh" else { throw SSHTunnelError.unsupportedAlias }

        var arguments: [String] = []
        let switches = ["-4", "-6", "-A", "-a", "-C", "-g", "-K", "-k", "-x"]
        let managed = ["-f", "-N", "-n", "-T", "-t", "-tt", "-q", "-v", "-vv", "-vvv", "-M"]
        let optionsWithValue = ["-B", "-b", "-c", "-D", "-F", "-I", "-i", "-J", "-L", "-l", "-m", "-o", "-p", "-R", "-S"]
        while let token = tokens.popFirst() {
            if !token.hasPrefix("-") {
                guard tokens.isEmpty, !token.isEmpty, !token.contains(where: \.isWhitespace),
                      !token.contains("$"), !token.contains("`") else { throw SSHTunnelError.unsupportedAlias }
                return arguments + [token]
            }
            if executable == "autossh", token == "-M" {
                guard tokens.popFirst().flatMap(Int.init) != nil else { throw SSHTunnelError.unsupportedAlias }
            } else if managed.contains(token) {
                continue
            } else if switches.contains(token) {
                arguments.append(token)
            } else if let option = optionsWithValue.first(where: { token.hasPrefix($0) }) {
                let suffix = token.dropFirst(option.count)
                let value = suffix.isEmpty ? tokens.popFirst() : String(suffix)
                guard let value, !value.isEmpty, !value.contains("$"), !value.contains("`") else {
                    throw SSHTunnelError.unsupportedAlias
                }
                if option != "-S" { arguments += [option, value] }
            } else {
                throw SSHTunnelError.unsupportedAlias
            }
        }
        throw SSHTunnelError.unsupportedAlias
    }

    static func hasForwarding(_ configuration: String) -> Bool {
        let settings = configuration.split(whereSeparator: \.isNewline)
            .map { $0.split(maxSplits: 1, whereSeparator: \.isWhitespace) }
        guard !settings.contains(where: { $0.first == "clearallforwardings" && $0.last == "yes" }) else { return false }
        return settings.contains { fields in
            fields.count == 2 && ["localforward", "remoteforward", "dynamicforward"].contains(fields[0])
        }
    }

    private static func words(_ input: some StringProtocol) throws -> [String] {
        var result: [String] = []
        var word = ""
        var quote: Character?
        var escaped = false
        var started = false
        for character in input {
            if escaped {
                word.append(character)
                escaped = false
            } else if character == "\\", quote != "'" {
                escaped = true
                started = true
            } else if let enclosing = quote {
                if character == enclosing { quote = nil } else { word.append(character) }
            } else if character == "'" || character == "\"" {
                quote = character
                started = true
            } else if character.isWhitespace {
                if started { result.append(word) }
                word = ""
                started = false
            } else if character == "#", !started {
                break
            } else {
                guard !";|&<>()".contains(character) else { throw SSHTunnelError.unsupportedAlias }
                word.append(character)
                started = true
            }
        }
        guard quote == nil, !escaped else { throw SSHTunnelError.unsupportedAlias }
        if started { result.append(word) }
        return result
    }
}
