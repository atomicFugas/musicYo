import Foundation

enum YandexDeviceLogin {
    private static let endpoint = URL(string: "https://oauth.yandex.ru")!
    private struct Credentials: Sendable {
        let clientID: String
        let clientSecret: String

        static var configured: Credentials? {
            let environment = ProcessInfo.processInfo.environment
            guard let clientID = environment["MUSICYO_YANDEX_CLIENT_ID"], !clientID.isEmpty,
                  let clientSecret = environment["MUSICYO_YANDEX_CLIENT_SECRET"], !clientSecret.isEmpty else {
                return nil
            }
            return Credentials(clientID: clientID, clientSecret: clientSecret)
        }
    }

    static var isConfigured: Bool { Credentials.configured != nil }

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.timeoutIntervalForRequest = 15
        return URLSession(configuration: config, delegate: SameOriginRedirects(), delegateQueue: nil)
    }()

    struct Code: Decodable {
        let userCode: String
        let verificationUrl: URL
        fileprivate let deviceCode: String
        fileprivate let expiresIn: Int
        fileprivate let interval: Int
    }

    private struct TokenReply: Decodable {
        let accessToken: String?
        let error: String?
    }

    enum Failure: LocalizedError {
        case expired, denied, unavailable

        var errorDescription: String? {
            switch self {
            case .expired: "Срок действия кода истёк. Запросите новый код."
            case .denied: "Вход отменён на стороне Яндекса."
            case .unavailable: "Яндекс не подтвердил подключение. Попробуйте снова."
            }
        }
    }

    static func requestCode() async throws -> Code {
        guard let credentials = Credentials.configured else { throw Failure.unavailable }
        let (data, status) = try await post("device/code", [
            "client_id": credentials.clientID,
            "device_id": UUID().uuidString.replacingOccurrences(of: "-", with: ""),
            "device_name": "musicYo"
        ])
        guard status == 200, let code = try? decode(Code.self, from: data),
              !code.userCode.isEmpty, !code.deviceCode.isEmpty, code.expiresIn > 0,
              code.verificationUrl.scheme == "https", code.verificationUrl.path() == "/device",
              ["ya.ru", "oauth.yandex.ru"].contains(code.verificationUrl.host()) else {
            throw Failure.unavailable
        }
        return code
    }

    static func waitForToken(_ code: Code) async throws -> String {
        guard let credentials = Credentials.configured else { throw Failure.unavailable }
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(code.expiresIn)
        var interval = max(1, code.interval)
        while clock.now < deadline {
            try await clock.sleep(until: min(deadline, clock.now + .seconds(interval)))
            guard clock.now < deadline else { break }
            let (data, status) = try await post("token", [
                "client_id": credentials.clientID, "client_secret": credentials.clientSecret,
                "grant_type": "device_code", "code": code.deviceCode
            ])
            guard let reply = try? decode(TokenReply.self, from: data) else { throw Failure.unavailable }
            if status == 200, let token = reply.accessToken, !token.isEmpty { return token }
            switch reply.error {
            case "authorization_pending": continue
            case "slow_down": interval += 5
            case "access_denied": throw Failure.denied
            case "expired_token", "invalid_grant": throw Failure.expired
            default: throw Failure.unavailable
            }
        }
        throw Failure.expired
    }

    private static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(type, from: data)
    }

    private static func post(_ path: String, _ fields: [String: String]) async throws -> (Data, Int) {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        let body = fields.map { name, value in
            "\(name)=\(value.addingPercentEncoding(withAllowedCharacters: allowed)!)"
        }.joined(separator: "&")
        var request = URLRequest(url: endpoint.appending(path: path))
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(body.utf8)
        let (data, response) = try await session.data(for: request)
        guard let response = response as? HTTPURLResponse, response.url?.host() == endpoint.host() else {
            throw Failure.unavailable
        }
        return (data, response.statusCode)
    }

    private final class SameOriginRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest: URLRequest,
                        completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            guard let target = newRequest.url, target.scheme == endpoint.scheme,
                  target.host() == endpoint.host(), target.port == nil || target.port == 443 else {
                return completionHandler(nil)
            }
            completionHandler(newRequest)
        }
    }
}
