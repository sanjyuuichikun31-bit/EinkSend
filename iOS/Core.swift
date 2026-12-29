import CryptoKit
import Darwin
import Foundation
import Security

func digest(_ data: Data) -> String {
  SHA256.hash(data: data).map { String(format: "%02X", $0) }.joined()
}
struct Problem: LocalizedError {
  let message: String
  init(_ message: String) { self.message = message }
  var errorDescription: String? { message }
}
func local(_ ip: String) -> Bool {
  var addr = in_addr()
  guard inet_pton(AF_INET, ip, &addr) == 1 else { return false }
  let v = UInt32(bigEndian: addr.s_addr)
  return v >> 24 == 10 || v >> 20 == 0xac1 || v >> 16 == 0xc0a8
}
final class TLS: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
  let expected: String?
  var actual: String?
  var publicID: String?
  init(_ pin: String?) { expected = pin }
  func urlSession(
    _ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
  ) {
    guard let trust = challenge.protectionSpace.serverTrust,
      let cert = (SecTrustCopyCertificateChain(trust) as? [SecCertificate])?.first
    else {
      completionHandler(.cancelAuthenticationChallenge, nil)
      return
    }
    let pin = digest(SecCertificateCopyData(cert) as Data)
    actual = pin
    if let key = SecCertificateCopyKey(cert),
      let raw = SecKeyCopyExternalRepresentation(key, nil) as Data?, raw.count == 65, raw.first == 4
    {
      let header = Data([
        0x30, 0x59, 0x30, 0x13, 0x06, 0x07, 0x2a, 0x86, 0x48, 0xce, 0x3d, 0x02, 0x01, 0x06, 0x08,
        0x2a, 0x86, 0x48, 0xce, 0x3d, 0x03, 0x01, 0x07, 0x03, 0x42, 0,
      ])
      publicID = Data(SHA256.hash(data: header + raw)).base64EncodedString()
    }
    guard expected == pin else {
      completionHandler(.cancelAuthenticationChallenge, nil)
      return
    }
    completionHandler(.useCredential, URLCredential(trust: trust))
  }
  func urlSession(
    _ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
    completionHandler: @escaping (URLRequest?) -> Void
  ) { completionHandler(nil) }
}
func session(_ tls: TLS) -> URLSession {
  let cfg = URLSessionConfiguration.ephemeral
  cfg.urlCredentialStorage = nil
  cfg.httpCookieStorage = nil
  cfg.urlCache = nil
  cfg.timeoutIntervalForRequest = tls.expected == nil ? 8 : 120
  cfg.tlsMinimumSupportedProtocolVersion = .TLSv12
  return URLSession(configuration: cfg, delegate: tls, delegateQueue: nil)
}
func probe(_ url: URL) async throws -> (String, String) {
  let tls = TLS(nil)
  let client = session(tls)
  defer { client.invalidateAndCancel() }
  // No credentials or file are sent during first contact.
  do { _ = try await client.data(from: url) } catch {
    guard let pin = tls.actual else {
      let ns = error as NSError
      let code = ns.userInfo["_kCFStreamErrorCodeKey"] as? Int ?? 0
      throw Problem("未取得设备证书（\(ns.code) / \(code)）。请查看阅读器的 TLS 状态。")
    }
    // Complete a second handshake pinned to the candidate before prompting.
    let check = TLS(pin)
    let test = session(check)
    defer { test.invalidateAndCancel() }
    do {
      let (_, reply) = try await test.data(from: url)
      guard check.actual == pin, (reply as? HTTPURLResponse)?.statusCode == 401 else {
        throw Problem("设备响应异常，请重新选择阅读器。")
      }
    } catch {
      throw Problem("已读取证书，但二次握手或设备检查失败（\((error as NSError).code)）。请重新连接。")
    }
    return (pin, tls.publicID ?? "")
  }
  throw Problem("未读取到设备证书")
}
func call(
  _ url: URL, _ pin: String, _ headers: [String: String], _ body: Data? = nil, method: String? = nil
) async throws -> [String: Any] {
  let tls = TLS(pin)
  let client = session(tls)
  defer { client.invalidateAndCancel() }
  var req = URLRequest(url: url)
  req.timeoutInterval = ["/health", "/pair"].contains(url.path) ? 8 : 120
  req.httpMethod = method ?? (body == nil ? "GET" : "POST")
  req.allHTTPHeaderFields = headers
  req.httpBody = body
  let (data, response) = try await client.data(for: req)
  let status = (response as? HTTPURLResponse)?.statusCode
  if status == 401 { throw Problem("授权已失效，请重新连接并配对。") }
  if status == 403 && url.path != "/pair" { throw Problem("在阅读器「已授权设备」中点按这台设备，选择「允许文件管理」，再点刷新。") }
  if status == 412 { throw Problem("目标文件夹不存在或无法写入，请检查阅读器上的「接收目录」设置。") }
  if status == 507 { throw Problem("阅读器剩余空间不足") }
  if status == 422 { throw Problem("文件校验失败，请重试") }
  if status == 423 { throw URLError(.resourceUnavailable) }
  if status == 413 { throw Problem("文件超过接收端大小限制") }
  if status == 409 { throw Problem("目标已存在同名文件或文件夹，未覆盖。") }
  if status == 404 { throw Problem("目录或文件不可用。回收站在首次移入文件后创建。") }
  if status == 400 { throw Problem("请检查名称及目标路径，不能操作受限目录或移入自身。") }
  if status == 403 { throw Problem("请检查配对码。连续输错五次或超过两分钟后需重新添加。") }
  guard tls.actual == pin, status == 200,
    let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
  else { throw Problem("设备未确认请求，请检查接收端。") }
  return obj
}
func credential(_ pin: String, _ value: String? = nil) throws -> String? {
  var q: [String: Any] = [
    kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "app.einksend.ios",
    kSecAttrAccount as String: pin,
  ]
  if let value = value {
    let attr = [kSecValueData as String: Data(value.utf8)]
    var status = SecItemUpdate(q as CFDictionary, attr as CFDictionary)
    if status == errSecItemNotFound {
      q[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
      q[kSecValueData as String] = Data(value.utf8)
      status = SecItemAdd(q as CFDictionary, nil)
    }
    guard status == errSecSuccess else { throw Problem("钥匙串保存失败，请在阅读器撤销本次授权。") }
    return value
  }
  q[kSecReturnData as String] = true
  var result: CFTypeRef?
  let status = SecItemCopyMatching(q as CFDictionary, &result)
  if status == errSecItemNotFound { return nil }
  guard status == errSecSuccess, let data = result as? Data else { throw Problem("无法访问钥匙串") }
  return String(data: data, encoding: .utf8)
}
func checksum(_ file: URL) throws -> (Int, String) {
  let f = try FileHandle(forReadingFrom: file)
  defer { try? f.close() }
  var hash = SHA256()
  var n = 0
  while let d = try f.read(upToCount: 1024 * 1024), !d.isEmpty {
    try Task.checkCancellation()
    n += d.count
    hash.update(data: d)
  }
  return (n, hash.finalize().map { String(format: "%02x", $0) }.joined())
}
func transfer(
  _ file: URL, _ ip: String, _ pin: String, _ token: String, _ folder: String?, _ task: String,
  _ policy: String, _ modern: Bool, _ remove: Bool = false, filename: String? = nil,
  _ progress: @escaping (Int, Int) -> Void
) async throws -> String {
  guard (try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
    throw Problem("仅支持普通文件")
  }
  let (size, sha) = try checksum(file)
  let name = (filename ?? file.lastPathComponent).addingPercentEncoding(
    withAllowedCharacters: .alphanumerics)!
  let url = URL(string: "https://" + ip + ":8788/upload?name=" + name)!
  var h = [
    "X-EinkMate-Token": token, "X-EinkMate-SHA256": sha, "Content-Type": "application/octet-stream",
  ]
  if let folder = folder { h["X-Folder"] = folder }
  var obj: [String: Any]
  if modern {
    h["X-Task"] = task
    h["X-Total"] = String(size)
    h["X-Conflict"] = policy
    if remove {
      _ = try await call(url, pin, h, method: "DELETE")
      return ""
    }
    obj = try await call(url, pin, h)
    let f = try FileHandle(forReadingFrom: file)
    defer { try? f.close() }
    var previous = -1
    while let offset = obj["offset"] as? Int {
      try Task.checkCancellation()
      guard offset > previous, offset <= size else { throw Problem("接收进度异常") }
      previous = offset
      progress(offset, size)
      try f.seek(toOffset: UInt64(offset))
      let data = try f.read(upToCount: min(2_097_152, size - offset)) ?? Data()
      if data.isEmpty && offset < size { throw Problem("文件读取中断") }
      h["X-Offset"] = String(offset)
      h["Content-Length"] = String(data.count)
      obj = try await call(url, pin, h, data)
    }
  } else {
    guard size <= 268_435_456, policy == "rename" else { throw Problem("请先发送接收端更新") }
    let client = session(TLS(pin))
    defer { client.invalidateAndCancel() }
    var request = URLRequest(url: url)
    request.httpMethod = "POST"
    request.allHTTPHeaderFields = h
    let (data, response) = try await client.upload(for: request, fromFile: file)
    guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw Problem("请检查旧版接收端") }
    obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
  }
  guard obj["status"] as? String == "saved", obj["bytes"] as? Int == size,
    (obj["sha256"] as? String)?.lowercased() == sha, let path = obj["path"] as? String
  else { throw Problem("未确认完整性，请先检查阅读器。") }
  let routes = try? Options.read()
  let nameOnDevice =
    routes?.destinations.first(where: { $0.id == pin })?.name
    ?? ("EinkSend-" + String(pin.prefix(6)))
  Receipt(
    filename: filename ?? file.lastPathComponent, reader: nameOnDevice, path: path, bytes: size
  ).record()
  return path
}

struct Reader: Identifiable {
  let ip: String, name: String, id: String, publicID: String
  var health: URL { URL(string: "https://\(ip):8788/health")! }
}
func encoded(_ path: String) -> String { Data(("/" + path).utf8).base64EncodedString() }
func join(_ dir: String, _ name: String) -> String { dir.isEmpty ? name : dir + "/" + name }
func valid(_ name: String) -> Bool {
  !name.isEmpty && !name.hasPrefix(".") && !name.contains("/") && !name.contains("\\")
    && name.utf8.count <= 200 && name.rangeOfCharacter(from: .controlCharacters) == nil
    && name == name.trimmingCharacters(in: .whitespacesAndNewlines)
}
func sizeText(_ n: Int) -> String {
  ByteCountFormatter.string(fromByteCount: Int64(n), countStyle: .file)
}
struct Entry: Identifiable {
  let name: String, dir: Bool, size: Int
  var id: String { name }
  init?(_ item: [String: Any]) {
    guard let n = item["name"] as? String, valid(n), let d = item["dir"] as? Bool,
      let s = item["size"] as? Int
    else { return nil }
    name = n
    dir = d
    size = s
  }
}
struct Export: Identifiable {
  let url: URL
  let id = UUID()
}
func fetch(_ r: Reader, _ key: String, _ path: String, _ item: Entry) async throws -> URL {
  let tls = TLS(r.id)
  let client = session(tls)
  defer { client.invalidateAndCancel() }
  var req = URLRequest(url: URL(string: "https://\(r.ip):8788/files/download")!)
  req.allHTTPHeaderFields = ["X-EinkMate-Token": key, "X-Path": encoded(path)]
  let (tmp, reply) = try await client.download(for: req)
  defer { try? FileManager.default.removeItem(at: tmp) }
  guard tls.actual == r.id, let http = reply as? HTTPURLResponse, http.statusCode == 200,
    let sha = http.value(forHTTPHeaderField: "X-EinkMate-SHA256")
  else { throw Problem("下载失败，请刷新目录并检查授权。") }
  let (count, hash) = try checksum(tmp)
  guard hash == sha.lowercased(), count == item.size else { throw Problem("文件已变化或校验失败，请刷新后重试。") }
  let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
  let url = dir.appendingPathComponent(item.name)
  try FileManager.default.moveItem(at: tmp, to: url)
  return url
}

struct Destination: Codable, Identifiable {
  let id: String, ip: String, name: String
  var title: String { name + " · " + String(id.prefix(6)) }
  func connect() async throws -> String {
    guard local(ip), let key = try credential(id) else { throw Problem("请在 EinkSend 中连接这台阅读器。") }
    let response = try await call(
      URL(string: "https://\(ip):8788/health")!, id, ["X-EinkMate-Token": key])
    guard response["resume"] as? Bool == true else { throw Problem("需要新版接收端。") }
    return key
  }
}
struct Options: Codable {
  var destinations = [Destination]()
  // Build 171 and older stored one destination. An explicit empty list means manual mode.
  private var direct: String? = nil
  private var directIDs: [String]? = nil
  var quickTargets: Set<String> {
    let ids = Set(directIDs ?? direct.map { [$0] } ?? [])
    return ids.isSubset(of: Set(destinations.map(\.id))) ? ids : []
  }
  mutating func configureTargets(_ ids: Set<String>) throws {
    guard ids.isSubset(of: Set(destinations.map(\.id))) else {
      throw Problem("设备列表已变化，请重新选择阅读器。")
    }
    directIDs = ids.sorted()
    direct = nil
  }
  @discardableResult static func saveTargets(_ ids: Set<String>) throws -> Options {
    var current = try read()
    try current.configureTargets(ids)
    try current.save()
    return current
  }
  static var query: [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: "app.einksend.routes", kSecAttrAccount as String: "readers",
    ]
  }
  static func read() throws -> Options {
    var q = query
    q[kSecReturnData as String] = true
    var obj: CFTypeRef?
    let status = SecItemCopyMatching(q as CFDictionary, &obj)
    if status == errSecItemNotFound { return Options() }
    guard status == errSecSuccess, let data = obj as? Data else {
      throw Problem("无法读取共享钥匙串（\(status)）。")
    }
    return try JSONDecoder().decode(Options.self, from: data)
  }
  func save() throws {
    let values = [kSecValueData as String: try JSONEncoder().encode(self)]
    var status = SecItemUpdate(Self.query as CFDictionary, values as CFDictionary)
    if status == errSecItemNotFound {
      var q = Self.query
      q[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
      q[kSecValueData as String] = values[kSecValueData as String]
      status = SecItemAdd(q as CFDictionary, nil)
    }
    guard status == errSecSuccess else { throw Problem("无法保存分享偏好（\(status)）。") }
  }
  static func record(_ r: Reader, _ title: String) throws {
    var options = try read()
    options.destinations.removeAll { $0.id == r.id }
    options.destinations.append(Destination(id: r.id, ip: r.ip, name: title))
    try options.save()
  }
}
struct PairTicket {
  let address: String
  let fingerprint: String
  let digits: String
  init?(_ raw: String) {
    guard raw.utf8.count <= 71 else { return nil }
    let p = raw.components(separatedBy: ":")
    guard p.count == 4, p[0] == "ES3", local(p[1]), p[2].utf8.count == 44,
      let bytes = Data(base64Encoded: p[2]), bytes.count == 32, bytes.base64EncodedString() == p[2],
      p[3].utf8.count == 6, p[3].utf8.allSatisfy({ $0 >= 48 && $0 <= 57 })
    else { return nil }
    address = p[1]
    fingerprint = bytes.map { String(format: "%02X", $0) }.joined()
    digits = p[3]
  }
}

struct Receipt: Codable, Identifiable {
  var id = UUID()
  var date = Date()
  let filename: String, reader: String, path: String, bytes: Int
  static var query: [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: "app.einksend.recent", kSecAttrAccount as String: "outgoing",
    ]
  }
  static func load() -> [Receipt] {
    var q = query
    q[kSecReturnData as String] = true
    var result: CFTypeRef?
    guard SecItemCopyMatching(q as CFDictionary, &result) == errSecSuccess,
      let data = result as? Data
    else { return [] }
    return (try? JSONDecoder().decode([Receipt].self, from: data)) ?? []
  }
  static func clear() { SecItemDelete(query as CFDictionary) }
  func record() {
    let rows = ([self] + Self.load()).prefix(40)
    guard let data = try? JSONEncoder().encode(Array(rows)) else { return }
    let attr = [kSecValueData as String: data]
    if SecItemUpdate(Self.query as CFDictionary, attr as CFDictionary) == errSecItemNotFound {
      var q = Self.query
      q[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
      q[kSecValueData as String] = data
      SecItemAdd(q as CFDictionary, nil)
    }
  }
}

// The same device/file pair keeps its task ID across retries in one share sheet.
struct ShareBatch {
  private var tasks = [String: [String]]()
  private(set) var completed = [String: Int]()
  mutating func taskID(for id: String, count: Int) -> String {
    if tasks[id] == nil { tasks[id] = (0..<count).map { _ in UUID().uuidString } }
    return tasks[id]![completed[id, default: 0]]
  }
  mutating func confirm(_ id: String) { completed[id, default: 0] += 1 }
  func next(_ id: String) -> Int { completed[id, default: 0] }
  func remaining(_ readers: [Destination], count: Int) -> [Destination] {
    readers.filter { next($0.id) < count }
  }
}
