import Foundation
import Darwin

let providerProcessLock = NSLock()
var activeProviderProcess: Process?
var providerShutdownRequested = false

func startProvider(_ process: Process) throws {
  providerProcessLock.lock()
  defer { providerProcessLock.unlock() }
  guard !providerShutdownRequested else { throw Failure(message: "モデル処理を中止しました。") }
  try process.run()
  activeProviderProcess = process
}

func stopProvider(_ process: Process) {
  providerProcessLock.lock()
  defer { providerProcessLock.unlock() }
  if activeProviderProcess === process { activeProviderProcess = nil }
  if process.isRunning {
    process.terminate()
    let deadline = ProcessInfo.processInfo.systemUptime + 0.5
    while process.isRunning && ProcessInfo.processInfo.systemUptime < deadline { usleep(10_000) }
    if process.isRunning { kill(process.processIdentifier, SIGKILL) }
  }
  process.waitUntilExit()
}
signal(SIGTERM, SIG_IGN)
let terminationSource = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .global())
terminationSource.setEventHandler {
  providerProcessLock.lock()
  providerShutdownRequested = true
  let process = activeProviderProcess
  providerProcessLock.unlock()
  if let process { stopProvider(process) }
  exit(143)
}
terminationSource.resume()

struct Failure: LocalizedError {
  let message: String
  var errorDescription: String? { message }
}

struct Model: Codable {
  let id: String
  let displayName: String
  var supportedReasoningEfforts: [String] = []
  var defaultReasoningEffort: String? = nil
}
struct Provider: Codable {
  let id: String
  let displayName: String
  let kind: String
  let locality: String
  let available: Bool
  let models: [Model]
  let detail: String
}
struct Note: Codable {
  let start, end: Double
  let pitch, velocity, channel: Int
}
struct MusicalContext: Codable {
  let span: Double
  let tempo: Double?
  let timeSignature: String?
  let source: String?
  let sourceId: UInt64?
  let sourceRevision: UInt64?
  let sourceKind: String?
}
struct ContextSource: Codable {
  let role: String
  let notes: [Note]
  let sourceId, sourceRevision: UInt64?
}
struct ConversationTurn: Codable {
  let role, content: String
}
struct GenerationPayload: Codable {
  let version: Int
  let instruction, purpose: String
  let musicalContext: MusicalContext
  let notes: [Note]
  let contexts: [ContextSource]?
  let keyRoot, scale: Int?
  let targetSpan: Double?
  let variation: Int?
  let conversation: [ConversationTurn]?
}
struct GenerateRequest: Codable {
  let providerId, model: String
  var reasoningEffort: String? = nil
  let endpoint: String?
  let payload: GenerationPayload
}
struct GenerationResponse: Codable {
  let notes: [Note]
  let message: String
  let suggestions: [String]
}
struct GenerationUsage: Codable {
  let provider, model: String
  let inputTokens, outputTokens, durationMs: Int
  let estimated: Bool
}
struct RateLimitWindow: Codable {
  let usedPercent: Double
  let windowDurationMins: Int?
  let resetsAt: Int64?
}
struct CloudRateLimits: Codable {
  let provider: String
  let planType: String?
  let ordinaryUsageAllowed: Bool?
  let primary, secondary: RateLimitWindow?
  let creditsBalance: String?
}
struct StreamEvent: Codable {
  let type: String
  let stage: String?
  let message: String?
  let result: GenerationResponse?
  let usage: GenerationUsage?
}

func normalizedCodexRateLimits(_ response: [String: Any]) throws -> CloudRateLimits {
  guard let snapshot = response["rateLimits"] as? [String: Any] else {
    throw Failure(message: "Codexの利用枠を読み取れません")
  }
  func window(_ value: Any?) -> RateLimitWindow? {
    guard let object = value as? [String: Any],
      let used = object["usedPercent"] as? NSNumber else { return nil }
    return RateLimitWindow(usedPercent: used.doubleValue,
      windowDurationMins: (object["windowDurationMins"] as? NSNumber)?.intValue,
      resetsAt: (object["resetsAt"] as? NSNumber)?.int64Value)
  }
  let credits = snapshot["credits"] as? [String: Any]
  return CloudRateLimits(provider: "codex", planType: snapshot["planType"] as? String,
    ordinaryUsageAllowed: response["ordinaryUsageAllowed"] as? Bool,
    primary: window(snapshot["primary"]), secondary: window(snapshot["secondary"]),
    creditsBalance: credits?["balance"] as? String)
}

// A bounded stdio exchange; poll/read avoids availableData blocking past the deadline.
func codexRPC(_ method: String, params: [String: Any], pathOverride: String? = nil, timeout: Double = 10) throws -> [String: Any] {
  guard let path = pathOverride ?? executable("codex") else { throw Failure(message: "codex が見つかりません") }
  let process = Process(), input = Pipe(), output = Pipe()
  process.executableURL = URL(fileURLWithPath: path)
  process.arguments = ["app-server", "--stdio"]
  process.standardInput = input; process.standardOutput = output
  process.standardError = FileHandle.nullDevice
  try startProvider(process)
  defer {
    try? input.fileHandleForWriting.close()
    stopProvider(process)
    try? output.fileHandleForReading.close()
  }
  func write(_ value: [String: Any]) throws {
    var data = try JSONSerialization.data(withJSONObject: value); data.append(10)
    try input.fileHandleForWriting.write(contentsOf: data)
  }
  try write(["id": 1, "method": "initialize", "params": [
    "clientInfo": ["name": "merlai", "version": "0.1"],
    "capabilities": ["experimentalApi": true, "requestAttestation": false]]])
  let deadline = ProcessInfo.processInfo.systemUptime + timeout
  var buffer = Data(), requested = false
  while ProcessInfo.processInfo.systemUptime < deadline {
    var descriptor = pollfd(fd: output.fileHandleForReading.fileDescriptor, events: Int16(POLLIN), revents: 0)
    let ready = poll(&descriptor, 1, 100)
    if ready < 0 { if errno == EINTR { continue }; break }
    if ready == 0 { continue }
    var bytes = [UInt8](repeating: 0, count: 8192)
    let count = Darwin.read(descriptor.fd, &bytes, bytes.count)
    if count <= 0 { break }
    buffer.append(contentsOf: bytes.prefix(count))
    if buffer.count > 8_000_000 { throw Failure(message: "Codex応答が大きすぎます") }
    while let newline = buffer.firstIndex(of: 10) {
      let line = Data(buffer.prefix(upTo: newline)); buffer.removeSubrange(...newline)
      guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
        let id = object["id"] as? Int else { continue }
      if let error = object["error"] as? [String: Any] {
        throw Failure(message: error["message"] as? String ?? "Codex RPC error")
      }
      if id == 1 && !requested {
        try write(["method": "initialized"])
        try write(["id": 2, "method": method, "params": params]); requested = true
      } else if id == 2, let result = object["result"] as? [String: Any] { return result }
    }
  }
  throw Failure(message: "Codex応答を取得できませんでした（終了または10秒のタイムアウト）")
}
func codexRateLimits() throws -> CloudRateLimits {
  try normalizedCodexRateLimits(codexRPC("account/rateLimits/read",
    params: ["excludeResetCreditDetails": true]))
}
func normalizedCodexModels(_ entries: [[String: Any]]) -> [Model] {
  entries.compactMap { entry in
    guard entry["hidden"] as? Bool != true,
      let id = entry["model"] as? String, !id.isEmpty else { return nil }
    let efforts = (entry["supportedReasoningEfforts"] as? [[String: Any]] ?? [])
      .compactMap { $0["reasoningEffort"] as? String }
    return Model(id: id, displayName: entry["displayName"] as? String ?? id,
      supportedReasoningEfforts: efforts, defaultReasoningEffort: entry["defaultReasoningEffort"] as? String)
  }
}
func codexModels(fetch: ([String: Any]) throws -> [String: Any] = { try codexRPC("model/list", params: $0) }) throws -> [Model] {
  var result: [Model] = [], cursor: String?, seen = Set<String>()
  for _ in 0..<10 {
    var params: [String: Any] = ["includeHidden": false, "limit": 100]
    if let cursor { params["cursor"] = cursor }
    let response = try fetch(params)
    guard let entries = response["data"] as? [[String: Any]] else {
      throw Failure(message: "Codexモデル一覧の形式が不正です")
    }
    for model in normalizedCodexModels(entries) where !result.contains(where: { $0.id == model.id }) {
      result.append(model)
    }
    cursor = response["nextCursor"] as? String
    guard let next = cursor, !next.isEmpty else { return result }
    guard seen.insert(next).inserted else { break }
  }
  throw Failure(message: "Codexモデル一覧のページ取得を完了できませんでした")
}
func codexSelectionArguments(model: String, effort: String?) throws -> [String] {
  var arguments: [String] = []
  if !model.isEmpty { arguments += ["--model", model] }
  if let effort, !effort.isEmpty {
    guard !model.isEmpty, ["none", "minimal", "low", "medium", "high", "xhigh", "max", "ultra"].contains(effort) else {
      throw Failure(message: "Codexの推論強度が不正です")
    }
    arguments += ["-c", "model_reasoning_effort=\"\(effort)\""]
  }
  return arguments
}

func executable(_ name: String) -> String? {
  let paths = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":")
  if let found = paths.map({ URL(fileURLWithPath: String($0)).appendingPathComponent(name).path })
    .first(where: { FileManager.default.isExecutableFile(atPath: $0) }) { return found }
  let extensions = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent(".vscode/extensions")
  guard let entries = try? FileManager.default.contentsOfDirectory(
    at: extensions, includingPropertiesForKeys: nil) else { return nil }
  for entry in entries where entry.lastPathComponent.lowercased().contains(name == "codex" ? "openai" : name) {
    let bin = entry.appendingPathComponent("bin")
    guard let platforms = try? FileManager.default.contentsOfDirectory(at: bin, includingPropertiesForKeys: nil)
    else { continue }
    for platform in platforms {
      let candidate = platform.appendingPathComponent(name).path
      if FileManager.default.isExecutableFile(atPath: candidate) { return candidate }
    }
  }
  return nil
}

func http(_ request: URLRequest, timeout: TimeInterval = 2) throws -> Data {
  let semaphore = DispatchSemaphore(value: 0)
  var result: Result<Data, Error>?
  let configuration = URLSessionConfiguration.ephemeral
  configuration.timeoutIntervalForRequest = timeout
  let task = URLSession(configuration: configuration).dataTask(with: request) { data, response, error in
    if let error { result = .failure(error) }
    else if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
      result = .failure(Failure(message: "HTTP \(http.statusCode)"))
    } else { result = .success(data ?? Data()) }
    semaphore.signal()
  }
  task.resume()
  guard semaphore.wait(timeout: .now() + timeout + 1) == .success, let result else {
    task.cancel()
    throw Failure(message: "Model provider timed out")
  }
  return try result.get()
}

func localModels(_ endpoint: String) -> [Model] {
  guard let url = URL(string: endpoint + "/v1/models"),
    let data = try? http(URLRequest(url: url)),
    let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
    let entries = object["data"] as? [[String: Any]]
  else { return [] }
  return entries.compactMap { entry in
    (entry["id"] as? String).map { Model(id: $0, displayName: $0) }
  }
}

func providers(manualEndpoint: String?) -> [Provider] {
  let codex = executable("codex")
  let claude = executable("claude")
  var models: [Model] = []
  var codexDetail = codex ?? "codex が見つかりません"
  if codex != nil {
    do {
      models = try codexModels()
      if models.isEmpty { codexDetail = "モデル一覧が空です。既定モデルを使用するか再検出してください。" }
    } catch { codexDetail = "モデル一覧を取得できません: \(error.localizedDescription)。再検出してください。既定モデルは利用できます。" }
  }
  var result = [
    Provider(id: "codex", displayName: "Codex CLI", kind: "cli", locality: "cloud",
      available: codex != nil, models: models, detail: codexDetail),
    Provider(id: "claude", displayName: "Claude CLI", kind: "cli", locality: "cloud",
      available: claude != nil, models: [], detail: claude ?? "claude が見つかりません"),
  ]
  for (id, name, endpoint) in [
    ("ollama", "Ollama", "http://127.0.0.1:11434"),
    ("lmstudio", "LM Studio", "http://127.0.0.1:1234"),
  ] {
    let models = localModels(endpoint)
    result.append(Provider(id: id, displayName: name, kind: "openai_compatible",
      locality: "local", available: !models.isEmpty, models: models,
      detail: models.isEmpty ? "\(endpoint) に接続できません" : endpoint))
  }
  if let endpoint = manualEndpoint, !endpoint.isEmpty {
    let clean = endpoint.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    let models = localModels(clean)
    result.append(Provider(id: "custom", displayName: "ローカル互換API", kind: "openai_compatible",
      locality: "local", available: !models.isEmpty, models: models,
      detail: models.isEmpty ? "\(clean) に接続できません" : clean))
  }
  return result
}

let codexGenerationTimeout: TimeInterval = 270

func run(_ path: String, _ arguments: [String], input: Data, timeout: TimeInterval = 120) throws -> Data {
  let process = Process()
  process.executableURL = URL(fileURLWithPath: path)
  process.arguments = arguments
  process.currentDirectoryURL = FileManager.default.temporaryDirectory
  let files = FileManager.default
  let scratch = files.temporaryDirectory.appendingPathComponent("merlai-" + UUID().uuidString, isDirectory: true)
  try files.createDirectory(at: scratch, withIntermediateDirectories: false,
                            attributes: [.posixPermissions: 0o700])
  defer { try? files.removeItem(at: scratch) }
  let inputURL = scratch.appendingPathComponent("input")
  let outputURL = scratch.appendingPathComponent("output")
  let errorURL = scratch.appendingPathComponent("error")
  try input.write(to: inputURL)
  let stdin = try FileHandle(forReadingFrom: inputURL)
  defer { try? stdin.close() }
  try files.removeItem(at: inputURL)
  try Data().write(to: outputURL)
  try Data().write(to: errorURL)
  let stdout = try FileHandle(forWritingTo: outputURL)
  let stderr = try FileHandle(forWritingTo: errorURL)
  defer { try? stdout.close(); try? stderr.close() }
  process.standardInput = stdin
  process.standardOutput = stdout
  process.standardError = stderr
  let deadline = ProcessInfo.processInfo.systemUptime + timeout
  try startProvider(process)
  defer { stopProvider(process) }
  while process.isRunning && ProcessInfo.processInfo.systemUptime < deadline {
    Thread.sleep(forTimeInterval: 0.05)
  }
  if process.isRunning {
    throw Failure(message: "モデルの生成が\(Int(timeout))秒でタイムアウトしました。範囲を短くするか、推論の強さを下げて再試行してください。")
  }
  try? stdout.synchronize()
  try? stderr.synchronize()
  let output = try Data(contentsOf: outputURL)
  guard process.terminationStatus == 0 else {
    let message = (try? String(contentsOf: errorURL, encoding: .utf8)) ?? ""
    throw Failure(message: diagnosticSummary(message))
  }
  return output
}

func diagnosticSummary(_ diagnostic: String) -> String {
  if diagnostic.contains("invalid_json_schema") { return "モデルが出力形式を拒否しました。Merlaiを更新してください。" }
  if diagnostic.localizedCaseInsensitiveContains("login") ||
    diagnostic.localizedCaseInsensitiveContains("unauthorized") || diagnostic.contains("401") {
    return "モデルへログインできていません。CLIのログイン状態を確認してください。"
  }
  if diagnostic.localizedCaseInsensitiveContains("timed out") {
    return "モデルの応答がタイムアウトしました。再試行してください。"
  }
  let errors = diagnostic.split(separator: "\n").map(String.init)
    .filter { $0.hasPrefix("ERROR:") }
  if let last = errors.last {
    let value = String(last.dropFirst("ERROR:".count)).trimmingCharacters(in: .whitespaces)
    if let data = value.data(using: .utf8),
      let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
      let error = object["error"] as? [String: Any], let message = error["message"] as? String {
      return String(message.prefix(300))
    }
    return String(value.prefix(300))
  }
  return "モデルの実行に失敗しました。再試行するか、内蔵ルールを選んでください。"
}

let schema = #"{"type":"object","properties":{"notes":{"type":"array","items":{"type":"object","properties":{"start":{"type":"number"},"end":{"type":"number"},"pitch":{"type":"integer"},"velocity":{"type":"integer"},"channel":{"type":"integer"}},"required":["start","end","pitch","velocity","channel"],"additionalProperties":false}},"message":{"type":"string"},"suggestions":{"type":"array","items":{"type":"string"}}},"required":["notes","message","suggestions"],"additionalProperties":false}"#

func validateStrictSchema(_ value: Any) -> Bool {
  guard let object = value as? [String: Any] else { return true }
  if let properties = object["properties"] as? [String: Any] {
    guard Set(object["required"] as? [String] ?? []) == Set(properties.keys) else { return false }
    if !properties.values.allSatisfy(validateStrictSchema) { return false }
  }
  if let items = object["items"], !validateStrictSchema(items) { return false }
  return true
}

func selfTest() throws {
  let models = normalizedCodexModels([
    ["id": "catalog-id", "model": "wire-model", "displayName": "Model", "defaultReasoningEffort": "low",
     "supportedReasoningEfforts": [["reasoningEffort": "low"], ["reasoningEffort": "high"]]],
    ["model": "hidden", "hidden": true]])
  precondition(models.count == 1 && models[0].id == "wire-model")
  precondition(models[0].supportedReasoningEfforts == ["low", "high"])
  let selection = try codexSelectionArguments(model: "wire-model", effort: "high")
  precondition(selection == ["--model", "wire-model", "-c", "model_reasoning_effort=\"high\""])
  let defaults = try codexSelectionArguments(model: "", effort: nil)
  precondition(defaults.isEmpty)
  var page = 0
  let paged = try codexModels { params in
    page += 1
    if page == 1 { return ["data": [["model": "a"]], "nextCursor": "next"] }
    precondition(params["cursor"] as? String == "next")
    return ["data": [["model": "a"], ["model": "b"]]]
  }
  precondition(paged.map(\.id) == ["a", "b"] && page == 2)
  let empty = try codexModels { _ in ["data": []] }
  precondition(empty.isEmpty)
  do {
    _ = try codexModels { _ in ["data": [], "nextCursor": "repeat"] }
    preconditionFailure("Repeated cursor must fail")
  } catch {}
  let fixture = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: fixture) }
  try "#!/bin/sh\nwhile read line; do :; done\n".write(to: fixture, atomically: true, encoding: .utf8)
  try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fixture.path)
  let start = ProcessInfo.processInfo.systemUptime
  do {
    _ = try codexRPC("model/list", params: [:], pathOverride: fixture.path, timeout: 0.15)
    preconditionFailure("Silent server must time out")
  } catch { precondition(ProcessInfo.processInfo.systemUptime - start < 2) }
  let largeInput = Data(repeating: 65, count: 256 * 1024)
  let echoed = try run("/bin/cat", [], input: largeInput, timeout: 5)
  precondition(echoed == largeInput)
  do {
    _ = try run("/bin/sh", ["-c", "trap '' TERM; exec /bin/sleep 5"], input: largeInput, timeout: 0.2)
    preconditionFailure("Silent provider must time out")
  } catch let failure as Failure {
    precondition(failure.message.contains("タイムアウト"))
  }

  let value = try JSONSerialization.jsonObject(with: Data(schema.utf8))
  guard validateStrictSchema(value) else { throw Failure(message: "Model schema is not strict") }
  let response = try JSONDecoder().decode(GenerationResponse.self, from:
    Data(#"{"notes":[{"start":0,"end":0.5,"pitch":60,"velocity":80,"channel":0}],"message":"one octave up","suggestions":["shorten the ending"]}"#.utf8))
  let usage = GenerationUsage(provider: "test", model: "test", inputTokens: 10,
    outputTokens: 4, durationMs: 20, estimated: true)
  let event = StreamEvent(type: "result", stage: "complete", message: response.message,
    result: response, usage: usage)
  guard try JSONDecoder().decode(StreamEvent.self, from: JSONEncoder().encode(event))
    .usage?.inputTokens == 10 else { throw Failure(message: "Usage event did not round-trip") }
  let limits = try normalizedCodexRateLimits([
    "ordinaryUsageAllowed": true,
    "rateLimits": [
      "planType": "plus",
      "primary": ["usedPercent": 35, "windowDurationMins": 300, "resetsAt": 1_795_931_671],
      "secondary": ["usedPercent": 98, "windowDurationMins": 10_080, "resetsAt": 1_795_976_526],
      "credits": ["balance": "0"],
    ],
  ])
  guard limits.primary?.usedPercent == 35, limits.secondary?.windowDurationMins == 10_080,
    limits.planType == "plus" else { throw Failure(message: "Rate limits did not normalize") }
}

func prompt(_ payload: GenerationPayload) throws -> Data {
  let data = try JSONEncoder().encode(payload)
  let json = String(decoding: data, as: UTF8.self)
  return Data(("You are a MIDI phrase editor. Return only JSON matching the supplied schema. " +
    "Keep every note inside musicalContext.span and MIDI ranges. " +
    "Use contexts as role-labeled musical evidence. Respect keyRoot and scale when supplied. " +
    "Use conversation as prior user and assistant turns; the latest instruction is authoritative. " +
    "For continue, extend the motif through targetSpan rather than replacing its identity. " +
    "When continuing with variation 0, repeat the source motif, preserving its pitches and rhythm, and trim at targetSpan. " +
    "For edit, preserve the source unless the instruction requests a change. " +
    "For bass, chords, or counter_melody, create that role using the source as musical context. Request:\n" + json).utf8)
}

func generate(_ request: GenerateRequest, progress: ((String, String) -> Void)? = nil) throws -> GenerationResponse {
  let input = try prompt(request.payload)
  let raw: Data
  progress?("connecting", "\(request.providerId)へ接続しています")
  switch request.providerId {
  case "codex":
    guard let path = executable("codex") else { throw Failure(message: "codex が見つかりません") }
    let schemaURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
    try Data(schema.utf8).write(to: schemaURL, options: .atomic)
    defer { try? FileManager.default.removeItem(at: schemaURL) }
    let outputURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
    defer { try? FileManager.default.removeItem(at: outputURL) }
    var args = ["exec", "--ephemeral", "--skip-git-repo-check", "--sandbox", "read-only",
      "--output-schema", schemaURL.path, "--output-last-message", outputURL.path]
    args += try codexSelectionArguments(model: request.model, effort: request.reasoningEffort)
    args.append("-")
    progress?("generating", "CodexがMIDI候補を生成しています")
    _ = try run(path, args, input: input, timeout: codexGenerationTimeout)
    raw = try Data(contentsOf: outputURL)
  case "claude":
    guard let path = executable("claude") else { throw Failure(message: "claude が見つかりません") }
    var args = ["--print", "--output-format", "json", "--json-schema", schema]
    if !request.model.isEmpty { args += ["--model", request.model] }
    progress?("generating", "ClaudeがMIDI候補を生成しています")
    let envelope = try run(path, args, input: input)
    if let object = try JSONSerialization.jsonObject(with: envelope) as? [String: Any],
      let value = object["structured_output"] ?? object["result"] {
      raw = try JSONSerialization.data(withJSONObject: value)
    } else { raw = envelope }
  default:
    let endpoint: String
    switch request.providerId {
    case "ollama": endpoint = "http://127.0.0.1:11434"
    case "lmstudio": endpoint = "http://127.0.0.1:1234"
    default: endpoint = request.endpoint ?? ""
    }
    guard let url = URL(string: endpoint.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/v1/chat/completions") else {
      throw Failure(message: "ローカルAPIのURLが不正です")
    }
    var urlRequest = URLRequest(url: url)
    urlRequest.httpMethod = "POST"
    urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
    urlRequest.httpBody = try JSONSerialization.data(withJSONObject: [
      "model": request.model,
      "messages": [["role": "user", "content": String(decoding: input, as: UTF8.self)]],
      "response_format": ["type": "json_object"],
      "stream": false,
    ])
    progress?("generating", "ローカルモデルがMIDI候補を生成しています")
    let envelope = try http(urlRequest, timeout: 120)
    let object = try JSONSerialization.jsonObject(with: envelope) as? [String: Any]
    guard let choices = object?["choices"] as? [[String: Any]],
      let message = choices.first?["message"] as? [String: Any],
      let content = message["content"] as? String
    else { throw Failure(message: "モデル応答を読み取れません") }
    raw = Data(content.utf8)
  }
  progress?("validating", "モデル応答を検証しています")
  return try JSONDecoder().decode(GenerationResponse.self, from: raw)
}

func emit(_ event: StreamEvent) throws {
  var data = try JSONEncoder().encode(event)
  data.append(0x0a)
  FileHandle.standardOutput.write(data)
}

do {
  let args = Array(CommandLine.arguments.dropFirst())
  switch args.first {
  case "providers":
    let endpoint = args.count > 1 ? args[1] : nil
    FileHandle.standardOutput.write(try JSONEncoder().encode(providers(manualEndpoint: endpoint)))
  case "generate":
    let data = FileHandle.standardInput.readDataToEndOfFile()
    FileHandle.standardOutput.write(try JSONEncoder().encode(generate(JSONDecoder().decode(GenerateRequest.self, from: data))))
  case "generate-stream":
    let data = FileHandle.standardInput.readDataToEndOfFile()
    let request = try JSONDecoder().decode(GenerateRequest.self, from: data)
    let started = Date()
    let inputBytes = try prompt(request.payload).count
    try emit(StreamEvent(type: "status", stage: "preparing", message: "MIDIと指示を準備しています", result: nil, usage: nil))
    let result = try generate(request) { stage, message in
      try? emit(StreamEvent(type: "status", stage: stage, message: message, result: nil, usage: nil))
    }
    let outputBytes = try JSONEncoder().encode(result).count
    let usage = GenerationUsage(provider: request.providerId,
      model: request.model.isEmpty ? "default" : request.model,
      inputTokens: max(1, (inputBytes + 3) / 4), outputTokens: max(1, (outputBytes + 3) / 4),
      durationMs: Int(-started.timeIntervalSinceNow * 1000), estimated: true)
    try emit(StreamEvent(type: "result", stage: "complete", message: result.message,
      result: result, usage: usage))
  case "limits":
    guard args.count > 1, args[1] == "codex" else {
      throw Failure(message: "このproviderは契約利用枠の取得に対応していません")
    }
    FileHandle.standardOutput.write(try JSONEncoder().encode(codexRateLimits()))
  case "self-test":
    try selfTest()
    FileHandle.standardOutput.write(Data("ModelBridge self-test passed\n".utf8))
  default: throw Failure(message: "usage: ModelBridge providers [endpoint] | generate | limits codex")
  }
} catch {
  if CommandLine.arguments.dropFirst().first == "generate-stream" {
    try? emit(StreamEvent(type: "error", stage: "failed", message: error.localizedDescription,
      result: nil, usage: nil))
  }
  FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
  exit(1)
}
