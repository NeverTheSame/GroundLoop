import ArgumentParser
import Foundation
import GroundLoop

private final class LocalOnly: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

struct OmniRoute: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "omniroute",
        abstract: "Select a personal OmniRoute API budget resetting within 48 hours. Defaults to printing only the selected variable name.")

    enum Provider: String, ExpressibleByArgument { case openai, anthropic }
    @Argument(help: "Provider for the pre-scoped OmniRoute keys.") var provider: Provider
    @Option(help: "Worst-case request cost in USD.") var cost: String
    @Option(help: "Amount to keep in each window in USD.") var reserve: String
    @Option(help: "OmniRoute port on 127.0.0.1.") var port: UInt16 = 20128

    @Option(help: "Send one billable stdin prompt to this bare model ID using the selected key.")
    var sendModel: String?
    @Option(help: "Output token cap for --send-model.") var maxTokens: Int = 256

    mutating func run() async throws {
        func dollars(_ text: String) throws -> Decimal {
            guard text.wholeMatch(of: /[0-9]{1,9}(\.[0-9]{1,6})?/) != nil,
                  let number = Decimal(string: text, locale: Locale(identifier: "en_US_POSIX")) else {
                throw ValidationError("Enter USD as a decimal with up to six fractional digits.")
            }
            return number
        }
        let requestCost = try dollars(cost)
        let minimum = try dollars(reserve)
        guard requestCost > 0, port > 0 else { throw ValidationError("Cost and port must be positive.") }
        let prefix = "GL_OMNI_\(provider.rawValue.uppercased())_"
        let keys = ProcessInfo.processInfo.environment.filter {
            $0.key.hasPrefix(prefix) && $0.key.dropFirst(prefix.count).wholeMatch(of: /[A-Z0-9_]+/) != nil
        }
        guard !keys.isEmpty else { throw ValidationError("No scoped router keys found. Set \(prefix)A first.") }
        var body: Data?
        if let sendModel {
            guard sendModel.wholeMatch(of: /[a-zA-Z0-9][a-zA-Z0-9._-]{0,149}/) != nil,
                  (1...8192).contains(maxTokens) else { throw ValidationError("Invalid model or token cap.") }
            let input = FileHandle.standardInput.readDataToEndOfFile()
            guard input.count <= 65_536, let prompt = String(data: input, encoding: .utf8),
                  !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw ValidationError("Provide a nonempty UTF-8 prompt up to 64 KiB on stdin.")
            }
            body = try JSONSerialization.data(withJSONObject: [
                "model": "\(provider.rawValue)/\(sendModel)",
                "messages": [["role": "user", "content": prompt]],
                "max_tokens": maxTokens, "stream": false
            ])
        }
        let config = URLSessionConfiguration.ephemeral
        config.connectionProxyDictionary = [:]
        config.urlCredentialStorage = nil
        config.httpCookieStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForResource = 120
        let session = URLSession(configuration: config, delegate: LocalOnly(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var snapshots = [String: OmniBudget.Snapshot]()
        for (name, key) in keys.sorted(by: { $0.key < $1.key }) {
            let url = URL(string: "http://127.0.0.1:\(port)/api/usage/om-usage?format=json")!
            var request = URLRequest(url: url, timeoutInterval: 5)
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
            guard !key.isEmpty, let (data, response) = try? await session.data(for: request),
                  (response as? HTTPURLResponse)?.statusCode == 200,
                  let snapshot = try? JSONDecoder().decode(OmniBudget.Snapshot.self, from: data),
                  snapshot.allowed else {
                throw ValidationError("Cannot verify \(name). Check local OmniRoute and allowUsageCommand.")
            }
            snapshots[name] = snapshot
        }
        guard let choice = OmniBudget.choose(snapshots, now: Date(), reserve: minimum, request: requestCost) else {
            throw ValidationError("No eligible budget resets in the next 48 hours.")
        }
        guard let body else {
            print(choice.name)
            return
        }
        guard let key = keys[choice.name] else { throw ValidationError("Selected key unavailable.") }
        let endpoint = URL(string: "http://127.0.0.1:\(port)/v1/chat/completions")!
        var chat = URLRequest(url: endpoint, timeoutInterval: 120)
        chat.httpMethod = "POST"
        chat.httpBody = body
        chat.setValue("application/json", forHTTPHeaderField: "Content-Type")
        chat.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        guard let (data, response) = try? await session.data(for: chat),
              (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw ValidationError("Request failed or outcome unknown. Check OmniRoute usage before retrying.")
        }
        FileHandle.standardOutput.write(data)
    }
}
