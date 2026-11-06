import Foundation
import CodexUsageCore

final class AppServerClient {
    struct Pending { var method: String; var started: Date; var callback: (Result<[String: Any], Error>, Date) -> Void }
    enum Failure: LocalizedError { case message(String); var errorDescription: String? { if case .message(let s) = self { return s }; return nil } }
    private let queue: DispatchQueue
    private let home: URL
    private var process: Process?
    private var input: FileHandle?
    private var output: FileHandle?
    private var framer = JSONLFramer()
    private var pending: [Int: Pending] = [:]
    private var nextID = 0
    private var generation = UUID()
    private var proxyAttempted = false
    private(set) var ready = false
    var onReady: (() -> Void)?
    var onNotification: ((String, [String: Any]) -> Void)?
    var onFailure: ((String) -> Void)?
    init(home: URL, queue: DispatchQueue) { self.home = home; self.queue = queue }
    private func executable() -> String? {
        let env = ProcessInfo.processInfo.environment
        let candidates = [env["CODEX_USAGE_CLI"] ?? "", NSHomeDirectory() + "/.local/bin/codex", "/opt/homebrew/bin/codex", "/usr/local/bin/codex", "/Applications/Codex.app/Contents/Resources/codex"]
        return candidates.first { !$0.isEmpty && FileManager.default.isExecutableFile(atPath: $0) }
    }
    func connect() {
        guard process == nil else { return }
        guard let binary = executable() else { onFailure?("未找到 Codex CLI"); return }
        let socket = home.appendingPathComponent("app-server-control/app-server-control.sock").path
        let proxy = !proxyAttempted && FileManager.default.fileExists(atPath: socket)
        if proxy { proxyAttempted = true }
        let p = Process(), stdin = Pipe(), stdout = Pipe()
        p.executableURL = URL(fileURLWithPath: binary)
        p.arguments = proxy ? ["app-server", "proxy", "--sock", socket] : ["-c", "analytics.enabled=false", "app-server", "--stdio"]
        var env = ProcessInfo.processInfo.environment; env["CODEX_HOME"] = home.path; p.environment = env
        p.standardInput = stdin; p.standardOutput = stdout; p.standardError = FileHandle.nullDevice
        generation = UUID(); let current = generation
        process = p; input = stdin.fileHandleForWriting; output = stdout.fileHandleForReading; framer = JSONLFramer()
        stdout.fileHandleForReading.readabilityHandler = { [weak self] h in
            let bytes = h.availableData
            self?.queue.async { [weak self] in
                guard let self, self.generation == current else { return }
                if !bytes.isEmpty { self.framer.consume(bytes) { self.receive($0) } }
            }
        }
        p.terminationHandler = { [weak self] _ in self?.queue.async { [weak self] in
            guard let self, self.generation == current else { return }
            self.stop()
            if proxy { self.connect() } else { self.onFailure?("app-server 连接已断开") }
        } }
        do {
            try p.run()
            request("initialize", params: ["clientInfo": ["name": "codex_usage", "title": "Codex Usage", "version": "1.0.0"], "capabilities": ["experimentalApi": true]], timeout: proxy ? 4 : 15) { [weak self] result, _ in
                guard let self else { return }
                switch result {
                case .success:
                    self.send(["method": "initialized"]); self.ready = true; self.onReady?()
                case .failure(let error):
                    self.stop()
                    if proxy { self.connect() } else { self.onFailure?(error.localizedDescription) }
                }
            }
        } catch { stop(); onFailure?("无法启动 Codex CLI：\(error.localizedDescription)") }
    }
    func request(_ method: String, params: [String: Any] = [:], timeout: TimeInterval = 20, callback: @escaping (Result<[String: Any], Error>, Date) -> Void) {
        nextID += 1; let id = nextID
        pending[id] = Pending(method: method, started: Date(), callback: callback)
        send(["id": id, "method": method, "params": params])
        queue.asyncAfter(deadline: .now() + timeout) { [weak self] in
            guard let item = self?.pending.removeValue(forKey: id) else { return }
            item.callback(.failure(Failure.message("\(item.method) 请求超时")), item.started)
        }
    }
    private func send(_ object: [String: Any]) {
        guard var bytes = try? JSONSerialization.data(withJSONObject: object) else { return }; bytes.append(10)
        do { try input?.write(contentsOf: bytes) } catch { onFailure?("app-server 写入失败") }
    }
    private func receive(_ data: Data) {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        if let id = object["id"] as? Int, let request = pending.removeValue(forKey: id) {
            if let result = object["result"] as? [String: Any] { request.callback(.success(result), request.started) }
            else { let error = object["error"] as? [String: Any]; request.callback(.failure(Failure.message(error?["message"] as? String ?? "接口响应格式不受支持")), request.started) }
        } else if let method = object["method"] as? String {
            if let id = object["id"] { send(["id": id, "error": ["code": -32601, "message": "Read-only usage monitor"]]) }
            else { onNotification?(method, object["params"] as? [String: Any] ?? [:]) }
        }
    }
    func stop() {
        generation = UUID(); ready = false
        output?.readabilityHandler = nil; try? input?.close(); try? output?.close()
        input = nil; output = nil
        process?.terminationHandler = nil
        if process?.isRunning == true { process?.terminate() }
        process = nil
        pending = [:]
    }
}
