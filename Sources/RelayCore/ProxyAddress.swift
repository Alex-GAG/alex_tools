import Foundation

public struct ProxyCredentials: Codable, Equatable, Sendable {
    public let username: String
    public let password: String

    public init(username: String, password: String) throws {
        guard (1...255).contains(username.utf8.count), (1...255).contains(password.utf8.count) else {
            throw ProxyError.invalidInput("Логин и пароль должны содержать от 1 до 255 байт каждый.")
        }
        self.username = username
        self.password = password
    }

    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(username: fields.decode(String.self, forKey: .username),
                      password: fields.decode(String.self, forKey: .password))
    }
}

public struct ProxyAddress: Codable, Equatable, Sendable {
    public let host: String
    public let port: UInt16

    public var display: String {
        host.contains(":") ? "[\(host)]:\(port)" : "\(host):\(port)"
    }

    public init(host: String, port: UInt16) throws {
        guard !host.isEmpty, port > 0,
              !host.contains(where: { $0.isWhitespace || $0.isNewline }) else {
            throw ProxyError.invalidInput("Укажите адрес и порт от 1 до 65535.")
        }
        self.host = host
        self.port = port
    }

    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(host: fields.decode(String.self, forKey: .host), port: fields.decode(UInt16.self, forKey: .port))
    }

    public static func parse(_ line: String) throws -> (ProxyAddress, ProxyCredentials) {
        let input = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.contains(where: \.isNewline) else {
            throw ProxyError.invalidInput("Вставьте данные одного прокси одной строкой.")
        }
        let authority: Substring
        let hasScheme: Bool
        if let separator = input.firstIndex(of: ":"), input[separator...].hasPrefix("://") {
            let scheme = input[..<separator].lowercased()
            guard scheme == "socks5" || scheme == "socks5h" else {
                throw ProxyError.invalidInput("Выберите у провайдера прокси SOCKS5. Эта строка использует другой протокол.")
            }
            authority = input[separator...].dropFirst(3)
            hasScheme = true
        } else {
            authority = input[...]
            hasScheme = false
        }

        // In a provider string the password is the last field and may contain @, : or %.
        let provider = providerFields(authority)
        if let provider, !hasScheme || !authority.contains("@") {
            if authority.contains("@"), (try? urlFields(authority)) != nil {
                throw ProxyError.invalidInput("Эту строку можно прочитать двумя способами. Вставьте полный URL socks5://логин:пароль@хост:порт.")
            }
            return (try address(provider.endpoint),
                    try ProxyCredentials(username: String(provider.username), password: String(provider.password)))
        }
        return try urlFields(authority)
    }

    private static func urlFields(_ authority: Substring) throws -> (ProxyAddress, ProxyCredentials) {
        guard let delimiter = authority.lastIndex(of: "@") else {
            throw ProxyError.invalidInput("Вставьте строку socks5://логин:пароль@хост:порт или хост:порт:логин:пароль.")
        }
        let fields = authority[..<delimiter].split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        guard fields.count == 2, let username = fields[0].removingPercentEncoding,
              let password = fields[1].removingPercentEncoding else {
            throw ProxyError.invalidInput("Проверьте логин и пароль. В URL символ % в пароле записывается как %25.")
        }
        let endpoint = authority[authority.index(after: delimiter)...]
        return (try address(endpoint.hasSuffix("/") ? endpoint.dropLast() : endpoint),
                try ProxyCredentials(username: username, password: password))
    }

    private static func providerFields(
        _ input: Substring
    ) -> (endpoint: Substring, username: Substring, password: Substring)? {
        let hostEnd: Substring.Index
        if input.hasPrefix("["), let bracket = input.firstIndex(of: "]") {
            let after = input.index(after: bracket)
            guard after < input.endIndex, input[after] == ":" else { return nil }
            hostEnd = after
        } else {
            guard let colon = input.firstIndex(of: ":") else { return nil }
            hostEnd = colon
        }
        let rest = input[input.index(after: hostEnd)...]
        let fields = rest.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false)
        guard fields.count == 3, !fields[0].isEmpty,
              fields[0].utf8.allSatisfy({ (48...57).contains($0) }) else { return nil }
        return (input[..<fields[0].endIndex], fields[1], fields[2])
    }

    private static func address(_ endpoint: Substring) throws -> ProxyAddress {
        guard let url = URLComponents(string: "socks5://\(endpoint)"),
              let host = url.host, !host.isEmpty, url.user == nil, url.password == nil,
              url.path.isEmpty, url.query == nil, url.fragment == nil else {
            throw ProxyError.invalidInput("Проверьте адрес внешнего прокси. IPv6 указывается в квадратных скобках.")
        }
        guard let number = url.port, let port = UInt16(exactly: number), port > 0 else {
            throw ProxyError.invalidInput("Укажите порт внешнего прокси от 1 до 65535.")
        }
        let name = host.hasPrefix("[") && host.hasSuffix("]") ? String(host.dropFirst().dropLast()) : host
        return try ProxyAddress(host: name, port: port)
    }
}

public enum ProxyError: LocalizedError {
    case invalidInput(String)
    case invalidReply
    case disconnected
    case authentication
    case localNetworkDenied
    case denied(UInt8)
    case timeout

    public var errorDescription: String? {
        switch self {
        case .invalidInput(let message): return message
        case .invalidReply: return "Сервер вернул некорректный ответ."
        case .disconnected: return "Соединение закрыто."
        case .authentication: return "Сервер отклонил авторизацию. Проверьте логин и пароль."
        case .localNetworkDenied:
            return "macOS блокирует доступ к локальной сети. В AlexTools откройте «Основные → Локальная сеть»."
        case .denied(let code):
            switch code {
            case 2: return "Внешний прокси запрещает соединение с этим адресом."
            case 3, 4: return "Внешний прокси не смог найти адрес назначения."
            case 5: return "Сервер назначения отклонил соединение."
            default: return "Внешний прокси отклонил запрос SOCKS5 (код \(code))."
            }
        case .timeout: return "Сервер не ответил вовремя."
        }
    }
}
