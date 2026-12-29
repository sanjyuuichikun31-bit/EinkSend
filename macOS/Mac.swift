import Combine
import CryptoKit
import Darwin
import Network
import Security
import ServiceManagement
import SwiftUI
import UserNotifications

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
  cfg.timeoutIntervalForRequest = 120
  cfg.tlsMinimumSupportedProtocolVersion = .TLSv12
  return URLSession(configuration: cfg, delegate: tls, delegateQueue: nil)
}
func probe(_ url: URL) async throws -> String {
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
    return pin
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
  req.timeoutInterval = url.path == "/health" ? 8 : 120
  req.httpMethod = method ?? (body == nil ? "GET" : "POST")
  req.allHTTPHeaderFields = headers
  req.httpBody = body
  let (data, response) = try await client.data(for: req)
  let status = (response as? HTTPURLResponse)?.statusCode
  if status == 401 { throw Problem("授权已失效，请重新连接并配对。") }
  if status == 403 && url.path != "/pair" { throw Problem("在阅读器「已授权设备」中点按这台 Mac，选择「允许文件管理」，再点刷新。") }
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
    kSecClass as String: kSecClassGenericPassword,
    kSecAttrService as String: "local.einksend.preview", kSecAttrAccount as String: pin,
  ]
  if let value = value {
    let attr = [kSecValueData as String: Data(value.utf8)]
    var status = SecItemUpdate(q as CFDictionary, attr as CFDictionary)
    if status == errSecItemNotFound {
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
final class Discovery: NSObject, ObservableObject, NetServiceBrowserDelegate, NetServiceDelegate {
  let browser = NetServiceBrowser()
  var services = [String: NetService]()
  @Published var hosts = [String: String]()
  override init() {
    super.init()
    browser.delegate = self
    browser.searchForServices(ofType: "_einksend._tcp.", inDomain: "local.")
  }
  func netServiceBrowser(
    _ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool
  ) {
    services[service.name] = service
    service.delegate = self
    service.resolve(withTimeout: 6)
  }
  func netServiceBrowser(
    _ browser: NetServiceBrowser, didRemove service: NetService, moreComing: Bool
  ) {
    services.removeValue(forKey: service.name)?.stop()
    hosts.removeValue(forKey: service.name)
  }
  func netServiceDidResolveAddress(_ sender: NetService) {
    guard sender.port == 8788, services[sender.name] === sender else { return }
    for data in sender.addresses ?? [] {
      var a = sockaddr_in()
      guard data.count == MemoryLayout.size(ofValue: a) else { continue }
      _ = withUnsafeMutableBytes(of: &a) { data.copyBytes(to: $0) }
      guard a.sin_family == AF_INET else { continue }
      let ip = String(cString: inet_ntoa(a.sin_addr))
      if local(ip) {
        hosts[sender.name] = ip
        return
      }
    }
  }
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
  _ policy: String, _ modern: Bool, _ remove: Bool = false, _ progress: @escaping (Int, Int) -> Void
) async throws -> String {
  guard (try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
    throw Problem("仅支持普通文件")
  }
  let (size, sha) = try checksum(file)
  let name = file.lastPathComponent.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!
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
      let data = try f.read(upToCount: min(8_388_608, size - offset)) ?? Data()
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
  return path
}
func uploadFile(_ file: URL, _ ip: String, _ pin: String, _ key: String, _ folder: String?)
  async throws -> String
{
  let info = try await call(
    URL(string: "https://" + ip + ":8788/health")!, pin, ["X-EinkMate-Token": key])
  return try await transfer(
    file, ip, pin, key, folder, UUID().uuidString, "rename", info["resume"] as? Bool == true
  ) { _, _ in }
}
struct Device: Codable, Identifiable {
  let id: String
  var name: String, alias = "", client = ""
  var title: String { alias.isEmpty ? name : alias }
}
struct Link { let ip: String, key: String, modern: Bool, manager: Bool, folder: String }
let spool = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
  .appendingPathComponent("EinkSend3/Queue")
struct Job: Codable, Identifiable {
  var id = UUID().uuidString
  let pin: String, name: String
  var policy: String, state = "准备中", detail = "", date = Date()
  var dir: URL { spool.appendingPathComponent(id) }
  var file: URL { dir.appendingPathComponent(name) }
}
let prefs = UserDefaults.standard
@MainActor final class Model: ObservableObject {
  @Published var devices = [Device]()
  @Published var links = [String: Link]()
  @Published var selected = Set<String>()
  @Published var jobs = [Job]()
  @Published var hosts = [String: String]()
  @Published var message = ""
  @Published var ip = ""
  @Published var pin = ""
  @Published var code = ""
  @Published var picking = false
  @Published var history = false
  @Published var page = "设备管理"
  @Published var management = false
  @Published var login = SMAppService.mainApp.status == .enabled
  @Published var primary = ""
  var dismissPopover: (() -> Void)?
  var settings: NSWindow?, library: NSWindow?
  let network = NWPathMonitor()
  var discovery = Discovery(), subscription: AnyCancellable?
  var workers = [String: Task<Void, Never>]()
  var checking = Set<String>()
  var pending = [URL]()
  var destinations: [Device] { devices.filter { selected.contains($0.id) } }
  var active: [Job] { jobs.filter { $0.state != "完成" } }
  func title(_ id: String) -> String { devices.first { $0.id == id }?.title ?? "未连接" }
  init() {
    prefs.register(defaults: [
      "auto": true, "remember": true, "offline": true, "retry": true, "restore": true, "drag": true,
      "finder": true, "policy": "rename", "days": 7,
    ])
    if let data = prefs.data(forKey: "readers3"),
      let d = try? JSONDecoder().decode([Device].self, from: data)
    {
      devices = d
    }
    primary = prefs.string(forKey: "primary") ?? ""
    selected =
      prefs.bool(forKey: "remember")
      ? Set(prefs.stringArray(forKey: "targets") ?? [])
      : Set(devices.filter { $0.id == primary }.map { $0.id })
    if let data = try? Data(contentsOf: spool.appendingPathComponent("queue.json")),
      let saved = try? JSONDecoder().decode([Job].self, from: data)
    {
      jobs = saved.filter {
        $0.state != "完成"
          || Date().timeIntervalSince($0.date) < Double(prefs.integer(forKey: "days")) * 86400
      }
      for i in jobs.indices where ["准备中", "发送中", "等待", "重试中"].contains(jobs[i].state) {
        jobs[i].state =
          FileManager.default.fileExists(atPath: jobs[i].file.path)
          ? (prefs.bool(forKey: "restore") ? "等待" : "暂停") : "失败"
      }
    }
    observe()
    network.pathUpdateHandler = { [weak self] _ in
      Task { @MainActor in
        guard let self else { return }
        self.discovery.browser.stop()
        self.discovery = Discovery()
        self.observe()
      }
    }
    network.start(queue: DispatchQueue(label: "local.einksend.network"))
    Timer.scheduledTimer(withTimeInterval: 45, repeats: true) { [weak self] _ in
      Task { @MainActor in self?.scan() }
    }
  }
  func save() {
    prefs.set(try? JSONEncoder().encode(devices), forKey: "readers3")
    prefs.set(primary, forKey: "primary")
    prefs.set(Array(selected), forKey: "targets")
    do {
      try FileManager.default.createDirectory(
        at: spool, withIntermediateDirectories: true, attributes: [.posixPermissions: 448])
      try JSONEncoder().encode(jobs).write(
        to: spool.appendingPathComponent("queue.json"), options: .atomic)
    } catch { message = "无法保存队列 · " + error.localizedDescription }
  }
  func observe() {
    subscription = discovery.$hosts.sink { [weak self] h in
      self?.hosts = h
      self?.scan()
    }
  }
  func refresh() {
    discovery.browser.stop()
    discovery = Discovery()
    observe()
    scan(true)
  }
  func scan(_ force: Bool = false) {
    if force || prefs.bool(forKey: "auto") {
      for addr in Set(hosts.values).union(links.values.map { $0.ip }) { connect(addr, false) }
    }
  }
  func connect(_ addr: String, _ manual: Bool = true) {
    guard local(addr) else {
      message = "请输入局域网 IPv4 地址"
      return
    }
    if manual {
      ip = addr
      pin = ""
      code = ""
      message = "正在确认设备身份…"
    }
    if checking.contains(addr) && !manual { return }
    checking.insert(addr)
    Task {
      defer { checking.remove(addr) }
      let url = URL(string: "https://" + addr + ":8788/health")!
      do {
        let id = try await probe(url)
        if manual && ip != addr { return }
        links = links.filter { $0.value.ip != addr || $0.key == id }
        if let key = try credential(id) {
          do {
            let info = try await call(url, id, ["X-EinkMate-Token": key])
            guard info["version"] as? Int == 30 else { throw Problem("版本不兼容") }
            let name = info["device"] as? String ?? ("EinkSend-" + id.prefix(6))
            if !devices.contains(where: { $0.id == id }) {
              devices.append(Device(id: id, name: name))
              if devices.count == 1 {
                selected = [id]
                primary = id
              }
            }
            if let i = devices.firstIndex(where: { $0.id == id }) {
              let label = info["client"] as? String ?? ""
              if devices[i].name != name || devices[i].client != label {
                devices[i].name = name
                devices[i].client = label
              }
            }
            links[id] = Link(
              ip: addr, key: key, modern: info["resume"] as? Bool == true,
              manager: info["manager"] as? Bool == true, folder: info["bookFolder"] as? String ?? ""
            )
            if manual {
              message = "已连接 " + title(id)
              pin = ""
            }
            save()
            pump()
            return
          } catch let e as Problem where e.message.contains("授权已失效") { links[id] = nil }
        }
        if manual && ip == addr {
          pin = id
          message = "在阅读器点「添加设备」。预览版核对指纹前 12 位，新版核对全部。"
        }
      } catch {
        links = links.filter { $0.value.ip != addr }
        if manual { message = error.localizedDescription }
      }
    }
  }
  func pair() {
    let id = pin
    let addr = ip
    let number = code
    guard local(addr), !id.isEmpty, number.count == 6 else { return }
    code = ""
    pin = ""
    Task {
      do {
        let obj = try await call(
          URL(string: "https://" + addr + ":8788/pair")!, id,
          ["X-Pair-Code": number, "X-Client": "Mac-" + UUID().uuidString.prefix(6)], Data())
        guard let key = obj["token"] as? String, key.count == 43 else { throw Problem("配对失败") }
        _ = try credential(id, key)
        connect(addr)
      } catch {
        if ip == addr { pin = id }
        message = error.localizedDescription
      }
    }
  }
  func retryJob(_ j: Job, _ choice: String) {
    if let i = jobs.firstIndex(where: { $0.id == j.id }) {
      jobs[i].policy = choice
      change(j.id, "等待")
      pump()
    }
  }
  func forget(_ id: String) {
    guard !active.contains(where: { $0.pin == id }) else {
      message = "请先处理这台设备的队列"
      return
    }
    let status = SecItemDelete(
      [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "local.einksend.preview", kSecAttrAccount as String: id,
      ] as CFDictionary)
    guard status == errSecSuccess || status == errSecItemNotFound else {
      message = "钥匙串删除失败"
      return
    }
    devices.removeAll { $0.id == id }
    selected.remove(id)
    links[id] = nil
    if primary == id { primary = devices.first?.id ?? "" }
    message = "已从本机移除。请在阅读器撤销旧授权。"
    save()
  }
  func choose() {
    dismissPopover?()
    NSApp.activate(ignoringOtherApps: true)
    let panel = NSOpenPanel()
    panel.allowsMultipleSelection = true
    if panel.runModal() == .OK { add(panel.urls) }
  }
  func add(_ urls: [URL], only: String? = nil) {
    let ids = only.map { [$0] } ?? destinations.map { $0.id }
    if ids.isEmpty {
      pending += urls
      message = "请先勾选目标设备，再发送待选文件"
      show()
      return
    }
    for id in ids {
      if links[id] == nil && !prefs.bool(forKey: "offline") {
        message = title(id) + " 离线，未加入队列"
        continue
      }
      for file in urls {
        let job = Job(
          pin: id, name: file.lastPathComponent,
          policy: only == nil ? (prefs.string(forKey: "policy") ?? "rename") : "rename")
        jobs.append(job)
        Task {
          do {
            try await Task.detached {
              guard
                try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                  .isRegularFile == true,
                !(try file.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink ?? false)
              else { throw Problem("仅支持普通文件") }
              try FileManager.default.createDirectory(
                at: job.dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 448]
              )
              let tmp = job.dir.appendingPathComponent(".copy-" + job.id)
              try FileManager.default.copyItem(at: file, to: tmp)
              try FileManager.default.moveItem(at: tmp, to: job.file)
            }.value
            change(job.id, "等待")
            pump()
          } catch { change(job.id, "失败", error.localizedDescription) }
        }
      }
    }
    save()
  }
  func change(_ id: String, _ state: String, _ detail: String = "") {
    guard let i = jobs.firstIndex(where: { $0.id == id }) else { return }
    jobs[i].state = state
    jobs[i].detail = detail
    save()
  }
  func pump() {
    for (pin, link) in links where workers[pin] == nil {
      guard let job = jobs.first(where: { $0.pin == pin && $0.state == "等待" }) else { continue }
      change(job.id, "发送中")
      workers[pin] = Task {
        defer {
          workers[pin] = nil
          pump()
        }
        for attempt in 0...2 {
          do {
            try Task.checkCancellation()
            let start = Date()
            var base: Int?
            let path = try await transfer(
              job.file, link.ip, pin, link.key, nil, job.id, job.policy, link.modern
            ) { n, total in
              if base == nil { base = n }
              let speed =
                n > (base ?? 0)
                ? String(
                  format: " · %.1f MiB/s",
                  Double(n - (base ?? 0)) / 1_048_576 / max(0.01, Date().timeIntervalSince(start)))
                : ""
              Task { @MainActor in
                guard let i = self.jobs.firstIndex(where: { $0.id == job.id && $0.state == "发送中" })
                else { return }
                self.jobs[i].detail =
                  "\(100*n/max(total,1))% · "
                  + ByteCountFormatter.string(fromByteCount: Int64(total), countStyle: .file)
                  + speed
              }
            }
            let mb =
              Double((try? job.file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
              / 1_048_576
            let summary =
              path
              + String(
                format: " · %.2f MiB/s",
                max(0, mb - Double(base ?? 0) / 1_048_576)
                  / max(0.01, Date().timeIntervalSince(start)))
            change(job.id, "完成", summary)
            try? FileManager.default.removeItem(at: job.dir)
            if prefs.bool(forKey: "sound") { NSSound(named: "Glass")?.play() }
            if prefs.bool(forKey: "notifications") {
              let c = UNMutableNotificationContent()
              c.title = title(pin) + " 已接收"
              c.body = job.name
              try? await UNUserNotificationCenter.current().add(
                UNNotificationRequest(identifier: job.id, content: c, trigger: nil))
            }
            return
          } catch {
            if Task.isCancelled { return }
            if attempt < 2 && link.modern && prefs.bool(forKey: "retry") && error is URLError {
              change(job.id, "发送中", "正在重试")
              try? await Task.sleep(nanoseconds: 2_000_000_000)
              continue
            }
            if error is URLError && link.modern && prefs.bool(forKey: "offline") {
              if links[pin]?.ip == link.ip { links[pin] = nil }
              change(job.id, "等待", "等待重新连接")
            } else {
              change(job.id, "失败", error.localizedDescription)
            }
            return
          }
        }
      }
    }
  }
  func cancel(_ job: Job) {
    jobs.removeAll { $0.id == job.id }
    save()
    let link = links[job.pin]
    Task {
      if let l = link, l.modern {
        _ = try? await transfer(job.file, l.ip, job.pin, l.key, nil, job.id, job.policy, true, true)
        { _, _ in }
      }
      try? FileManager.default.removeItem(at: job.dir)
    }
  }
}
