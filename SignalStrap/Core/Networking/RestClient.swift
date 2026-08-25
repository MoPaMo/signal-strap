import Foundation

/// Thin async wrapper over `URLSession` for Signal's REST endpoints. Handles
/// basic-auth for authenticated calls and surfaces non-2xx responses as errors
/// carrying the status code so callers can branch (e.g. 409/410 during device
/// registration).
actor RestClient {
    private let session: URLSession

    init(session: URLSession = .shared) {
        self.session = session
    }

    struct Credentials {
        let username: String   // "<ACI>.<deviceId>"
        let password: String
    }

    struct HTTPResponse {
        let status: Int
        let body: Data
    }

    enum RestError: Error, CustomStringConvertible {
        case http(status: Int, body: Data)
        case invalidResponse

        var description: String {
            switch self {
            case let .http(status, body):
                return "HTTP \(status): \(String(decoding: body, as: UTF8.self))"
            case .invalidResponse:
                return "Invalid response"
            }
        }
    }

    func request(method: String, path: String, body: Data? = nil,
                 credentials: Credentials? = nil,
                 contentType: String = "application/json",
                 baseURL: URL = ServiceConfig.serviceURL) async throws -> HTTPResponse {
        var request = URLRequest(url: baseURL.appendingPathComponent(path))
        request.httpMethod = method
        request.setValue(ServiceConfig.userAgent, forHTTPHeaderField: "X-Signal-Agent")
        request.setValue(ServiceConfig.userAgent, forHTTPHeaderField: "User-Agent")
        if let body {
            request.httpBody = body
            request.setValue(contentType, forHTTPHeaderField: "Content-Type")
        }
        if let credentials {
            let token = "\(credentials.username):\(credentials.password)"
            let encoded = Data(token.utf8).base64EncodedString()
            request.setValue("Basic \(encoded)", forHTTPHeaderField: "Authorization")
        }

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw RestError.invalidResponse }
        guard (200 ..< 300).contains(http.statusCode) else {
            throw RestError.http(status: http.statusCode, body: data)
        }
        return HTTPResponse(status: http.statusCode, body: data)
    }
}
