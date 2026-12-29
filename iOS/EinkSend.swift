import AVFoundation
import Combine
import FileProvider
import Network
import Security
import SwiftUI
import UniformTypeIdentifiers
import VisionKit

typealias ViewState<Value> = SwiftUI.State<Value>

@main
struct EinkSendApp: App {
  var body: some Scene { WindowGroup { Readers() } }
}

final class Discovery: NSObject, ObservableObject, NetServiceBrowserDelegate, NetServiceDelegate {
  private var browser: NetServiceBrowser?
  private var fallback: NWBrowser?
  private var services = [String: NetService]()
  private var connections = [String: NWConnection]()
  private var alternateNames = Set<String>()
  private var retries = 0
  private var timer: DispatchWorkItem?
  @Published var hosts = [String: String]()
  @Published var failure: String?
  @Published var stage = "正在查找阅读器"
  private var known = [String: NetService]()
  private var tasks = [String: Task<Void, Never>]()
  private var generation = UUID()
  private var spaceDates = [String: Date]()
  @Published var space = [String: (Int, Int)]()
  @Published var managers = Set<String>()
  @Published var verified = [String: String]()
  @Published var detail = "等待 Bonjour 广播"
  private let cacheKey = "verifiedReaderIPs"
  private var cache: [String: String] {
    UserDefaults.standard.dictionary(forKey: cacheKey) as? [String: String] ?? [:]
  }
  func remember(_ pin: String, _ ip: String) {
    guard local(ip) else { return }
    var data = cache
    if data[pin] != ip {
      data[pin] = ip
      UserDefaults.standard.set(data, forKey: cacheKey)
    }
    verified[pin] = ip
  }
  private func verify(_ pin: String, _ ip: String) {
    let id = pin + "@" + ip
    guard local(ip), tasks[id] == nil else { return }
    let current = generation
    tasks[id] = Task { @MainActor [weak self] in
      do {
        guard let token = try credential(pin),
          let endpoint = URL(string: "https://" + ip + ":8788/health")
        else { return }
        let result = try await call(endpoint, pin, ["X-EinkMate-Token": token])
        guard !Task.isCancelled, self?.generation == current, result["version"] as? Int == 30 else {
          return
        }
        let r = Reader(ip: ip, name: "EinkSend-" + String(pin.prefix(6)), id: pin, publicID: "")
        try? Options.record(r, result["device"] as? String ?? r.name)
        self?.remember(pin, ip)
        if result["manager"] as? Bool == true {
          self?.managers.insert(pin)
          if let date = self?.spaceDates[pin], Date().timeIntervalSince(date) < 120 { return }
          let data = try await call(
            URL(string: "https://" + ip + ":8788/files/list")!, pin,
            ["X-EinkMate-Token": token, "X-Path": encoded("")])
          guard !Task.isCancelled, self?.generation == current, let free = data["free"] as? Int,
            let total = data["total"] as? Int
          else { return }
          self?.space[pin] = (free, total)
          self?.spaceDates[pin] = Date()
        }
      } catch {}
    }
  }
  private func findKnown() {
    let q: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "app.einksend.ios",
      kSecReturnAttributes as String: true, kSecMatchLimit as String: kSecMatchLimitAll,
    ]
    var result: CFTypeRef?
    guard SecItemCopyMatching(q as CFDictionary, &result) == errSecSuccess,
      let attrs = result as? [[String: Any]]
    else { return }
    for a in attrs {
      guard let pin = a[kSecAttrAccount as String] as? String,
        pin.range(of: "^[A-F0-9]{64}$", options: .regularExpression) != nil
      else { continue }
      if let ip = cache[pin] { verify(pin, ip) }
      let service = NetService(
        domain: "local.", type: "_einksend._tcp.", name: "EinkSend-" + String(pin.prefix(6)))
      known[pin] = service
      service.delegate = self
      service.resolve(withTimeout: 8)
    }
  }
  func stop() {
    generation = UUID()
    for task in tasks.values { task.cancel() }
    tasks.removeAll()
    for service in known.values {
      service.delegate = nil
      service.stop()
    }
    known.removeAll()
    managers.removeAll()
    verified.removeAll()
    stopBrowser()
  }
  var displayed: [String: String] {
    var rows = hosts
    for (pin, ip) in verified where !rows.values.contains(ip) {
      rows["EinkSend-" + String(pin.prefix(6))] = ip
    }
    return rows
  }
  private func stopBrowser() {
    timer?.cancel()
    timer = nil
    browser?.delegate = nil
    browser?.stop()
    browser = nil
    fallback?.cancel()
    fallback = nil
    alternateNames.removeAll()
    for item in connections.values { item.cancel() }
    connections.removeAll()
    for item in services.values {
      item.delegate = nil
      item.stop()
    }
    services.removeAll()
    hosts.removeAll()
  }
  func start() {
    stop()
    detail = "等待 Bonjour 广播"
    retries = 0
    begin()
    findKnown()
  }
  private func begin() {
    stopBrowser()
    failure = nil
    stage = retries == 0 ? "正在查找阅读器" : "重新查找中（\(retries)/2）"
    let search = NetServiceBrowser()
    browser = search
    search.delegate = self
    search.searchForServices(ofType: "_einksend._tcp.", inDomain: "local.")
    let task = DispatchWorkItem { [weak self, weak search] in
      guard let self, let search, self.browser === search, self.hosts.isEmpty else { return }
      self.alternate()
    }
    timer = task
    DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: task)
  }
  private func alternate() {
    let finder = NWBrowser(for: .bonjour(type: "_einksend._tcp", domain: "local."), using: .tcp)
    fallback = finder
    finder.stateUpdateHandler = { [weak self, weak finder] state in
      guard let self, let finder, self.fallback === finder else { return }
      switch state {
      case .waiting(let error), .failed(let error):
        self.stage = "本地网络暂不可用"
        self.failure = "请在「设置 → 隐私与安全性 → 本地网络」检查 EinkSend。\n\(error)"
      default: break
      }
    }
    finder.browseResultsChangedHandler = { [weak self, weak finder] results, _ in
      guard let self, let finder, self.fallback === finder else { return }
      let names = Set(
        results.compactMap { item -> String? in
          if case .service(let name, _, _, _) = item.endpoint { return name }
          return nil
        })
      for removed in self.alternateNames.subtracting(names) {
        self.connections.removeValue(forKey: removed)?.cancel()
        if self.services[removed] == nil { self.hosts.removeValue(forKey: removed) }
      }
      self.alternateNames = names
      if !names.isEmpty { self.detail = "Bonjour 已发现 " + String(names.count) + " 个服务" }
      for result in results {
        guard case .service(let name, _, _, _) = result.endpoint, name.hasPrefix("EinkSend-"),
          self.hosts[name] == nil, self.connections[name] == nil
        else { continue }
        self.stage = "已发现 \(name)，正在解析地址"
        let params = NWParameters.tcp
        (params.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options)?.version = .v4
        let connection = NWConnection(to: result.endpoint, using: params)
        self.connections[name] = connection
        connection.stateUpdateHandler = { [weak self, weak connection] state in
          guard let self, let connection, self.connections[name] === connection else { return }
          switch state {
          case .ready:
            if let endpoint = connection.currentPath?.remoteEndpoint,
              case .hostPort(let host, let port) = endpoint, port.rawValue == 8788,
              case .ipv4(let ip) = host
            {
              let address = ip.rawValue.map { String($0) }.joined(separator: ".")
              if local(address) { self.hosts[name] = address }
            }
          case .failed: break
          default: return
          }
          self.connections[name] = nil
          connection.cancel()
        }
        connection.start(queue: .main)
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self, weak connection] in
          guard let self, let connection, self.connections[name] === connection else { return }
          self.connections[name] = nil
          connection.cancel()
          if self.hosts.isEmpty { self.stage = "已发现阅读器，连接超时" }
        }
      }
    }
    finder.start(queue: .main)
    let task = DispatchWorkItem { [weak self, weak finder] in
      guard let self, let finder, self.fallback === finder else { return }
      for item in self.connections.values { item.cancel() }
      self.connections.removeAll()
      guard self.hosts.isEmpty else { return }
      if self.retries < 2 && self.failure == nil {
        self.retries += 1
        self.begin()
        return
      }
      if self.failure == nil {
        if self.services.isEmpty && !self.stage.hasPrefix("已发现") {
          self.stage = "未收到阅读器广播"
          self.failure = "检查本地网络权限和 Wi-Fi，或展开下方的手动连接。"
        } else {
          self.stage = "已发现阅读器，未取得可用地址"
          self.failure = "请尝试手动输入阅读器显示的局域网 IPv4 地址。"
        }
      }
    }
    timer = task
    DispatchQueue.main.asyncAfter(deadline: .now() + 6, execute: task)
  }
  func netServiceBrowser(_ browser: NetServiceBrowser, didNotSearch errorDict: [String: NSNumber]) {
    guard browser === self.browser else { return }
    stage = "发现服务启动失败"
    failure = "请检查 EinkSend 的本地网络权限（\(errorDict[NetService.errorCode]?.intValue ?? 0)）。"
  }
  func netServiceBrowser(
    _ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool
  ) {
    guard browser === self.browser else { return }
    services[service.name]?.stop()
    services[service.name] = service
    detail = "收到广播 · " + service.name
    service.delegate = self
    stage = "已发现 \(service.name)，正在解析地址"
    service.resolve(withTimeout: 6)
  }
  func netServiceBrowser(
    _ browser: NetServiceBrowser, didRemove service: NetService, moreComing: Bool
  ) {
    guard browser === self.browser else { return }
    services.removeValue(forKey: service.name)?.stop()
    if alternateNames.contains(service.name) { return }
    hosts.removeValue(forKey: service.name)
    connections.removeValue(forKey: service.name)?.cancel()
    if hosts.isEmpty { stage = "阅读器已离线，等待重新发现" }
  }
  func netService(_ sender: NetService, didNotResolve errorDict: [String: NSNumber]) {
    guard services[sender.name] === sender else { return }
    detail = "地址解析失败 · " + String(errorDict[NetService.errorCode]?.intValue ?? 0)
    stage = "已发现 \(sender.name)，地址解析失败"
  }
  func netServiceDidResolveAddress(_ sender: NetService) {
    let pin = known.first(where: { $0.value === sender })?.key
    guard sender.port == 8788, pin != nil || services[sender.name] === sender else { return }
    detail = "已解析服务，正在选择 IPv4 地址"
    for data in sender.addresses ?? [] {
      guard data.count == MemoryLayout<sockaddr_in>.size else { continue }
      let addr = data.withUnsafeBytes { $0.loadUnaligned(as: sockaddr_in.self) }
      guard addr.sin_family == AF_INET else { continue }
      let n = UInt32(bigEndian: addr.sin_addr.s_addr)
      guard n >> 24 == 10 || n >> 20 == 0xac1 || n >> 16 == 0xc0a8 else { continue }
      let ip = [24, 16, 8, 0].map { String((n >> $0) & 255) }.joined(separator: ".")
      if let pin = pin { verify(pin, ip) } else { hosts[sender.name] = ip }
      detail = "已取得局域网地址"
      return
    }
  }
}

struct Scan: UIViewControllerRepresentable {
  let result: (String) -> Void
  class Delegate: NSObject, DataScannerViewControllerDelegate {
    var done = false
    let result: (String) -> Void
    init(_ result: @escaping (String) -> Void) { self.result = result }
    func dataScanner(
      _ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem],
      allItems: [RecognizedItem]
    ) {
      for item in addedItems {
        if !done, case .barcode(let b) = item, let value = b.payloadStringValue {
          done = true
          dataScanner.stopScanning()
          result(value)
        }
      }
    }
  }
  func makeCoordinator() -> Delegate { Delegate(result) }
  func makeUIViewController(context: Context) -> DataScannerViewController {
    let view = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])])
    view.delegate = context.coordinator
    Task { @MainActor in do { try view.startScanning() } catch { result("") } }
    return view
  }
  func updateUIViewController(_ view: DataScannerViewController, context: Context) {}
}
struct Readers: View {
  @StateObject var discovery = Discovery()
  @Environment(\.scenePhase) var phase
  @ViewState var pending: Reader?
  @ViewState var connected: Reader?
  @ViewState var busy = false
  @ViewState var issue = ""
  @ViewState var address = ""
  @AppStorage("firstLaunch") var first: Double = 0
  @AppStorage("launchCount") var count = 0
  @ViewState var scanning = false
  @ViewState var scannedValue: String?
  func addReader() {
    guard !busy else { return }
    guard DataScannerViewController.isSupported else {
      issue = "此设备不支持扫码，请点阅读器名称，用六位码配对。"
      return
    }
    Task {
      guard await AVCaptureDevice.requestAccess(for: .video), DataScannerViewController.isAvailable
      else {
        issue = "相机不可用，请允许相机访问，或点阅读器名称用六位码配对。"
        return
      }
      issue = ""
      scanning = true
    }
  }
  func finishScan() {
    guard let raw = scannedValue else { return }
    scannedValue = nil
    guard let ticket = PairTicket(raw) else {
      issue =
        raw.hasPrefix("ES2:") || raw.hasPrefix("ES1:")
        ? "旧版阅读器请点设备名称配对，首页扫码需阅读器 3.1。" : "未识别到有效的 EinkSend 配对码，请在阅读器上重新点「添加设备」。"
      return
    }
    let pin = ticket.fingerprint
    let ip = ticket.address
    let device = UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone"
    busy = true
    Task {
      defer { busy = false }
      do {
        var headers = ["X-Pair-Code": ticket.digits, "X-Client": device]
        if let key = try credential(pin) { headers["X-EinkMate-Token"] = key }
        let reply = try await call(
          URL(string: "https://" + ip + ":8788/pair")!, pin, headers, Data())
        guard let token = reply["token"] as? String, token.count == 43 else {
          throw Problem("未收到有效授权。")
        }
        _ = try credential(pin, token)
        discovery.remember(pin, ip)
        connected = Reader(ip: ip, name: "EinkSend-" + String(pin.prefix(6)), id: pin, publicID: "")
      } catch let e as URLError where e.code == .cancelled || e.code == .secureConnectionFailed {
        issue = "无法验证阅读器证书，请检查两端 Wi-Fi 并重新扫码。"
      } catch { issue = error.localizedDescription }
    }
  }
  func open(_ name: String, _ ip: String) {
    guard !busy, local(ip) else { return }
    busy = true
    issue = ""
    Task {
      defer { busy = false }
      do {
        let (pin, publicID) = try await probe(URL(string: "https://\(ip):8788/health")!)
        let r = Reader(ip: ip, name: name, id: pin, publicID: publicID)
        if let key = try credential(pin) {
          do {
            _ = try await call(r.health, pin, ["X-EinkMate-Token": key])
            discovery.remember(pin, ip)
            connected = r
            return
          } catch let e as Problem where e.message.contains("授权已失效") {}
        }
        pending = r
      } catch { issue = error.localizedDescription }
    }
  }
  @Environment(\.horizontalSizeClass) var width
  @ViewState var scenes = [String: Int]()
  @ViewState var options = Options()
  @ViewState var selected = Set<String>()
  @ViewState var initialized = false
  @ViewState var history = [Receipt]()
  @ViewState var showHistory = false
  @ViewState var showQuick = false
  @ViewState var detail: Receipt?
  @ViewState var configuring: Destination?
  @ViewState var alias = ""
  @ViewState var aliases = [String: String]()
  @ViewState var manual = false
  @ViewState var picking = false
  @ViewState var targets = [Destination]()
  @ViewState var progress = ""
  @ViewState var fraction = 0.0
  @ViewState var summary = ""
  @ViewState var sheetFiles: Destination?
  @ViewState var mountedIDs = Set<String>()
  @ViewState var settingsError = ""
  @ViewState var manualSubmit = false
  @ViewState var connecting = false
  @ViewState var ready = false
  var paired: [Destination] {
    options.destinations.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
  }
  var online: Set<String> { Set(paired.filter { discovery.verified[$0.id] != nil }.map(\.id)) }
  var active: Set<String> { selected.intersection(online) }
  var nearby: [String] {
    discovery.hosts.keys.sorted().filter { key in
      guard let ip = discovery.hosts[key] else { return false }
      return !discovery.verified.values.contains(ip)
    }
  }
  func title(_ d: Destination) -> String { aliases[d.id] ?? d.name }
  func load() {
    options = (try? Options.read()) ?? Options()
    if !options.destinations.isEmpty {
      let store = UserDefaults.standard
      let old = store.dictionary(forKey: "readerScenes") as? [String: Int] ?? [:]
      scenes = ReaderScenes.assign(options.destinations.map(\.id), prior: old)
      if scenes != old { store.set(scenes, forKey: "readerScenes") }
    }
    history = Receipt.load()
    aliases =
      UserDefaults.standard.dictionary(forKey: "localReaderNames") as? [String: String] ?? [:]
    if !initialized && !options.destinations.isEmpty {
      initialized = true
      if let saved = UserDefaults.standard.stringArray(forKey: "sendSelection") {
        selected = Set(saved)
      } else if let pin = paired.first?.id {
        selected = [pin]
      }
    }
    #if ES_FILES
      Task {
        if let domains = try? await NSFileProviderManager.domains() {
          mountedIDs = Set(domains.map { $0.identifier.rawValue })
          for domain in domains {
            try? await NSFileProviderManager(for: domain)?.signalEnumerator(for: .rootContainer)
          }
        }
      }
    #endif
  }
  func choose(_ ids: Set<String>) {
    selected = ids
    UserDefaults.standard.set(Array(ids), forKey: "sendSelection")
  }
  func browse(_ d: Destination) {
    guard !busy else { return }
    guard let ip = discovery.verified[d.id] else {
      discovery.start()
      return
    }
    connected = Reader(ip: ip, name: title(d), id: d.id, publicID: "")
  }
  var quickSettings: some View {
    QuickSendSettings(readers: paired, online: online, aliases: aliases) { options = $0 }
  }
  var quickButton: some View {
    Button {
      showQuick = true
    } label: {
      Label("一键直传", systemImage: "paperplane.circle")
    }
  }
  func beginSend() {
    targets = paired.compactMap { d in
      guard active.contains(d.id), let ip = discovery.verified[d.id] else { return nil }
      return Destination(id: d.id, ip: ip, name: title(d))
    }
    if !targets.isEmpty { picking = true }
  }
  func sendAll(_ urls: [URL]) {
    guard !busy, !urls.isEmpty, !targets.isEmpty else { return }
    let batch = targets
    busy = true
    fraction = 0
    progress = "准备发送"
    Task { @MainActor in
      var finished = 0
      var failed = [String]()
      let total = batch.count * urls.count
      defer {
        progress = ""
        busy = false
        load()
      }
      for destination in batch {
        do {
          progress = "正在验证 " + destination.name
          let token = try await destination.connect()
          for url in urls {
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            let start = finished
            progress = destination.name + " · " + url.lastPathComponent
            do {
              _ = try await transfer(
                url, destination.ip, destination.id, token, nil, UUID().uuidString, "rename", true
              ) { n, size in
                let ratio = (Double(start) + Double(n) / Double(max(1, size))) / Double(total)
                DispatchQueue.main.async { fraction = max(fraction, ratio) }
              }
            } catch {
              failed.append(
                destination.name + " · " + url.lastPathComponent + "：" + error.localizedDescription)
            }
            finished += 1
            fraction = Double(finished) / Double(total)
          }
        } catch {
          for url in urls {
            failed.append(
              destination.name + " · " + url.lastPathComponent + "：" + error.localizedDescription)
          }
          finished += urls.count
          fraction = Double(finished) / Double(total)
        }
      }
      if failed.isEmpty {
        summary = "已将 \(urls.count) 个文件发送到 " + batch.map(\.name).joined(separator: "、")
      } else {
        issue = "已确认 \(total-failed.count)/\(total) 项。\n" + failed.prefix(4).joined(separator: "\n")
      }
    }
  }
  @ViewBuilder func tile(_ d: Destination) -> some View {
    ReaderTile(
      device: d, scene: scenes[d.id] ?? 0, title: title(d), selected: active.contains(d.id),
      online: online.contains(d.id),
      quick: options.quickTargets.contains(d.id),
      space: discovery.managers.contains(d.id) ? discovery.space[d.id] : nil,
      toggle: {
        if online.contains(d.id) {
          choose(active.symmetricDifference([d.id]))
        } else if let ip = discovery.hosts["EinkSend-" + String(d.id.prefix(6))] {
          open(d.name, ip)
        } else {
          discovery.start()
        }
      }, browse: { browse(d) },
      more: {
        alias = title(d)
        settingsError = ""
        configuring = d
      })
  }
  var dashboard: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 14) {
        HStack {
          Text("我的阅读器").font(.title3.bold())
          Spacer()
          if !online.isEmpty {
            Button(active == online ? "取消全选" : "全选") { choose(active == online ? [] : online) }
              .font(.subheadline)
          }
        }
        if !paired.isEmpty {
          LazyVGrid(columns: [GridItem(.adaptive(minimum: 312), spacing: 15)], spacing: 13) {
            ForEach(paired) { d in tile(d) }
          }
        }
        if paired.isEmpty || !nearby.isEmpty {
          VStack(alignment: .leading, spacing: 12) {
            if nearby.isEmpty {
              Label(discovery.stage, systemImage: "antenna.radiowaves.left.and.right").font(
                .headline)
              Text(discovery.failure ?? "在阅读器上点「添加设备」，扫描二维码即可连接。").foregroundStyle(.secondary).font(
                .subheadline)
              Button("扫码添加", action: addReader).buttonStyle(.borderedProminent)
            } else {
              Text("附近的阅读器").font(.subheadline).foregroundStyle(.secondary)
              ForEach(nearby, id: \.self) { key in
                Button {
                  if let ip = discovery.hosts[key] { open(key, ip) }
                } label: {
                  HStack {
                    Label(key, systemImage: "book.closed")
                    Spacer()
                    Image(systemName: "chevron.right")
                  }.frame(minHeight: 38)
                }
              }
            }
          }.frame(maxWidth: .infinity, alignment: .leading).padding(18).background(
            Color(uiColor: .secondarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: 22))
        }
        HStack {
          Text("最近传输").font(.title3.bold())
          Spacer()
          Button("全部记录") { showHistory = true }.font(.subheadline)
        }.padding(.top, 10)
        VStack(spacing: 0) {
          if history.isEmpty {
            Text("发送成功后，记录会显示在这里。").font(.subheadline).foregroundStyle(.secondary).frame(
              maxWidth: .infinity
            ).padding(.vertical, 24)
          }
          ForEach(history.prefix(3)) { entry in
            if entry.id != history.first?.id { Divider() }
            Button {
              detail = entry
            } label: {
              ReceiptRow(row: entry).padding(.vertical, 12)
            }.buttonStyle(.plain)
          }
        }.padding(.horizontal, 16).background(
          Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 22))
      }.padding(.horizontal, 20).padding(.vertical, 12).frame(maxWidth: 970)
    }.background(Color(uiColor: .systemGroupedBackground))
      .refreshable {
        discovery.start()
        load()
      }
      .safeAreaInset(edge: .bottom) {
        if busy {
          VStack(spacing: 8) {
            if progress.isEmpty {
              ProgressView("正在验证设备…")
            } else {
              Text(progress).lineLimit(1).truncationMode(.middle).font(.subheadline)
              ProgressView(value: fraction)
            }
          }.padding().frame(maxWidth: 480).background(
            .regularMaterial, in: RoundedRectangle(cornerRadius: 25)
          ).padding()
        } else {
          Button(action: beginSend) {
            HStack(spacing: 9) {
              Image(systemName: "paperplane.fill")
              Text(active.isEmpty ? "请选择阅读器" : "选择文件发送")
              if active.count > 1 {
                Text("\(active.count) 台").font(.caption.bold()).padding(6).background(
                  .white.opacity(0.2), in: Capsule())
              }
            }.font(.headline).frame(maxWidth: .infinity, minHeight: 56)
          }.buttonStyle(.plain).foregroundStyle(.white)
            .floatingBar(primary: true).opacity(active.isEmpty ? 0.48 : 1)
            .shadow(color: .blue.opacity(active.isEmpty ? 0 : 0.2), radius: 10, y: 5)
            .disabled(active.isEmpty).frame(maxWidth: 470).padding(.horizontal, 20).padding(
              .vertical, 10)
        }
      }
      .navigationTitle(width == .regular ? "传书" : "EinkSend")
      .toolbar {
        ToolbarItemGroup(placement: .navigationBarTrailing) {
          Button(action: addReader) { Label("扫码添加", systemImage: "qrcode.viewfinder") }
          Menu {
            Button {
              discovery.start()
              load()
            } label: {
              Label("重新查找", systemImage: "arrow.clockwise")
            }
            Button {
              manual = true
            } label: {
              Label("手动连接", systemImage: "network")
            }
            Button {
              showHistory = true
            } label: {
              Label("传输记录", systemImage: "clock")
            }
            quickButton
          } label: {
            Label("更多", systemImage: "ellipsis")
          }
        }
      }.disabled(busy)
  }
  var stack: some View {
    NavigationStack {
      dashboard.navigationDestination(
        isPresented: Binding(get: { connected != nil }, set: { if !$0 { connected = nil } })
      ) {
        if let r = connected {
          LibraryView(r: r).id(r.id).onDisappear {
            load()
            discovery.start()
          }
        }
      }
    }
  }
  @ViewBuilder var root: some View {
    if width == .regular {
      NavigationSplitView {
        List {
          Button {
            connected = nil
          } label: {
            Label("传书", systemImage: "paperplane")
          }
          Button {
            showHistory = true
          } label: {
            Label("传输记录", systemImage: "clock")
          }
          quickButton
          Section("我的阅读器") {
            ForEach(paired) { d in
              Button {
                browse(d)
              } label: {
                Label(title(d), systemImage: "book.closed")
              }.disabled(!online.contains(d.id))
            }
          }
          Section {
            Button(action: addReader) { Label("扫码添加", systemImage: "qrcode.viewfinder") }
            Button {
              manual = true
            } label: {
              Label("手动连接", systemImage: "network")
            }
          }
        }.navigationTitle("EinkSend").disabled(busy)
      } detail: {
        stack
      }
    } else {
      stack
    }
  }
  func devicePanel(_ d: Destination) -> some View {
    NavigationStack {
      Form {
        Section {
          ReaderAppearance(device: d, scene: scenes[d.id] ?? 0, editing: true)
          TextField("本机显示名称", text: $alias)
          Button("保存名称") {
            let name = String(alias.trimmingCharacters(in: .whitespacesAndNewlines).prefix(32))
            aliases[d.id] = name.isEmpty ? nil : name
            UserDefaults.standard.set(aliases, forKey: "localReaderNames")
            configuring = nil
          }
        }
        Section {
          NavigationLink {
            quickSettings
          } label: {
            LabeledContent("一键直传", value: options.quickTargets.contains(d.id) ? "已选此设备" : "未选此设备")
          }
          #if ES_FILES
            Toggle(
              "在「文件」中显示",
              isOn: Binding(
                get: { mountedIDs.contains(d.id) },
                set: { value in
                  let domain = NSFileProviderDomain(
                    identifier: NSFileProviderDomainIdentifier(rawValue: d.id),
                    displayName: title(d) + " · " + String(d.id.prefix(6)))
                  connecting = true
                  let complete: (Error?) -> Void = { err in
                    DispatchQueue.main.async {
                      connecting = false
                      if let err = err {
                        settingsError = err.localizedDescription
                      } else if value {
                        mountedIDs.insert(d.id)
                      } else {
                        mountedIDs.remove(d.id)
                      }
                    }
                  }
                  if value {
                    NSFileProviderManager.add(domain, completionHandler: complete)
                  } else {
                    NSFileProviderManager.remove(domain, completionHandler: complete)
                  }
                })
            ).disabled(
              connecting || (!mountedIDs.contains(d.id) && !discovery.managers.contains(d.id)))
          #endif
        } footer: {
          Text("一键直传只影响系统分享菜单。在阅读器上允许文件管理后，可在系统「文件」中读写。删除的文件会移入阅读器回收站。")
        }
        if !settingsError.isEmpty { Text(settingsError).foregroundStyle(.red) }
        Section("连接详情") {
          LabeledContent("设备", value: d.name)
          LabeledContent("地址", value: discovery.verified[d.id] ?? "未连接")
          Text(d.id).font(.caption.monospaced()).textSelection(.enabled)
          Button("重新查找") {
            configuring = nil
            discovery.start()
          }
        }
      }.navigationTitle(title(d)).navigationBarTitleDisplayMode(.inline)
        .toolbar { Button("完成") { configuring = nil } }
    }
  }
  var records: some View {
    NavigationStack {
      List {
        if history.isEmpty { Text("暂无记录").foregroundStyle(.secondary) }
        ForEach(history) { entry in
          DisclosureGroup {
            Text(entry.path).font(.footnote).textSelection(.enabled)
          } label: {
            ReceiptRow(row: entry)
          }
        }
        if !history.isEmpty { Button("清空本机传输记录", role: .destructive) { ready = true } }
      }.navigationTitle("传输记录").navigationBarTitleDisplayMode(.inline)
        .toolbar { Button("完成") { showHistory = false } }
        .confirmationDialog("清空本机记录？", isPresented: $ready, titleVisibility: .visible) {
          Button("清空记录", role: .destructive) {
            Receipt.clear()
            history = Receipt.load()
          }
        } message: {
          Text("不会删除阅读器中的文件。")
        }
    }
  }
  var body: some View {
    root
      .onAppear {
        load()
        discovery.start()
      }
      .onChange(of: phase) { p in
        if p == .active {
          load()
          discovery.start()
        } else if p == .background {
          discovery.stop()
        }
      }
      .onChange(of: discovery.verified) { _ in load() }
      .onChange(of: connected?.id) { _ in load() }
      .onChange(of: settingsError) { message in
        if configuring == nil && !message.isEmpty {
          issue = message
          settingsError = ""
        }
      }
      .fullScreenCover(isPresented: $scanning, onDismiss: finishScan) {
        NavigationStack {
          Scan { raw in
            scannedValue = raw
            scanning = false
          }
          .navigationTitle("扫描阅读器上的二维码").navigationBarTitleDisplayMode(.inline)
          .toolbar {
            Button("取消") {
              scannedValue = nil
              scanning = false
            }
          }
        }
      }
      .sheet(item: $pending) { r in
        PairView(r: r) {
          discovery.remember(r.id, r.ip)
          pending = nil
          connected = r
        }
      }
      .sheet(item: $configuring) { d in devicePanel(d) }
      .sheet(isPresented: $showQuick, onDismiss: load) {
        NavigationStack {
          quickSettings.toolbar {
            ToolbarItem(placement: .cancellationAction) {
              Button("取消") { showQuick = false }
            }
          }
        }
      }
      .sheet(isPresented: $showHistory) { records }
      .sheet(
        isPresented: $manual,
        onDismiss: {
          if manualSubmit {
            manualSubmit = false
            open(address, address)
          }
        }
      ) {
        NavigationStack {
          Form {
            Section("阅读器地址") {
              TextField("局域网 IPv4 地址", text: $address).keyboardType(.numbersAndPunctuation)
                .autocorrectionDisabled()
              Button("连接") {
                manualSubmit = true
                manual = false
              }.disabled(!local(address))
            }
            Section("发现状态") {
              Text(discovery.stage)
              Text(discovery.failure ?? discovery.detail).foregroundStyle(.secondary)
              Button("检查本地网络权限") {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                  UIApplication.shared.open(url)
                }
              }
            }
          }.navigationTitle("手动连接").navigationBarTitleDisplayMode(.inline).toolbar {
            Button("取消") { manual = false }
          }
        }.presentationDetents([.medium, .large])
      }
      .sheet(item: $detail) { row in
        NavigationStack {
          Form {
            ReceiptRow(row: row)
            Text(row.path).textSelection(.enabled)
          }.navigationTitle("已送达").navigationBarTitleDisplayMode(.inline).toolbar {
            Button("完成") { detail = nil }
          }
        }.presentationDetents([.medium, .large])
      }
      .fileImporter(
        isPresented: $picking, allowedContentTypes: [.item], allowsMultipleSelection: true
      ) { result in
        switch result {
        case .success(let urls): sendAll(urls)
        case .failure(let error): issue = error.localizedDescription
        }
      }
      .alert("操作未完成", isPresented: Binding(get: { !issue.isEmpty }, set: { if !$0 { issue = "" } }))
    {
      Button("好") { issue = "" }
    } message: {
      Text(issue)
    }
      .alert(
        "发送完成", isPresented: Binding(get: { !summary.isEmpty }, set: { if !$0 { summary = "" } })
      ) {
        Button("好") { summary = "" }
      } message: {
        Text(summary)
      }
  }
}
extension View {
  @ViewBuilder func floatingBar(primary: Bool = false) -> some View {
    if #available(iOS 26.0, *) {
      if primary {
        self.glassEffect(.regular.tint(.blue).interactive(), in: Capsule())
      } else {
        self.glassEffect(.regular.interactive(), in: Capsule())
      }
    } else if primary {
      self.background(Color.blue, in: Capsule())
    } else {
      self.background(.regularMaterial, in: Capsule())
    }
  }
}
private enum ReaderShape: String, CaseIterable {
  case classic = "直板"
  case keys = "侧键"
  case pocket = "口袋"
  case note = "大屏"
  case grip = "大屏侧键"
  // Body and panel share a physical coordinate system. The final fit is uniform.
  var geometry: (width: CGFloat, height: CGFloat, screen: CGRect) {
    switch self {
    case .classic: return (109, 149, CGRect(x: 8, y: 8, width: 93, height: 124))
    case .keys: return (143, 158, CGRect(x: 7, y: 7, width: 107, height: 142.6667))
    case .pocket: return (80, 160, CGRect(x: 7, y: 10, width: 66, height: 140))
    case .note: return (183, 235, CGRect(x: 18, y: 12, width: 157, height: 209.3333))
    case .grip: return (196, 226, CGRect(x: 30, y: 8, width: 157, height: 209.3333))
    }
  }
}

private enum ReaderScenes {
  static let count = 6
  static func assign(_ ids: [String], prior: [String: Int]) -> [String: Int] {
    let current = Set(ids)
    var result = prior.filter { current.contains($0.key) && (0..<count).contains($0.value) }
    var uses = Array(repeating: 0, count: count)
    for v in result.values { uses[v] += 1 }
    for id in current.sorted() where result[id] == nil {
      let index = uses.firstIndex(of: uses.min()!)!
      result[id] = index
      uses[index] += 1
    }
    return result
  }
  static func draw(_ c: CGContext, _ size: CGSize, _ kind: ReaderShape, _ light: Bool, _ scene: Int)
  {
    c.saveGState()
    defer { c.restoreGState() }
    let d = kind.geometry
    let scale = min(size.width / d.width, size.height / d.height, size.height / 226)
    c.translateBy(x: (size.width - d.width * scale) / 2, y: (size.height - d.height * scale) / 2)
    c.scaleBy(x: scale, y: scale)
    func shade(_ v: CGFloat) { c.setFillColor(gray: v, alpha: 1) }
    func rect(
      _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ v: CGFloat, _ r: CGFloat = 0
    ) {
      shade(v)
      c.addPath(
        CGPath(
          roundedRect: CGRect(x: x, y: y, width: w, height: h), cornerWidth: r, cornerHeight: r,
          transform: nil))
      c.fillPath()
    }
    func circle(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat, _ v: CGFloat) {
      shade(v)
      c.fillEllipse(in: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r))
    }
    func path(_ v: CGFloat, _ points: [CGFloat], _ width: CGFloat = 0) {
      c.beginPath()
      for i in stride(from: 0, to: points.count, by: 2) {
        let p = CGPoint(x: points[i], y: points[i + 1])
        if i == 0 { c.move(to: p) } else { c.addLine(to: p) }
      }
      if width > 0 {
        c.setStrokeColor(gray: v, alpha: 1)
        c.setLineWidth(width)
        c.strokePath()
      } else {
        shade(v)
        c.closePath()
        c.fillPath()
      }
    }
    let radius: CGFloat = kind == .pocket ? 12 : (kind == .grip || kind == .note ? 6 : 8)
    rect(0, 0, d.width, d.height, light ? 0.68 : 0.08, radius)
    rect(1.5, 1.5, d.width - 3, d.height - 3, light ? 0.94 : 0.18, radius - 1)
    let key: CGFloat = light ? 0.50 : 0.39
    switch kind {
    case .grip:
      rect(23, 1, 1.5, 224, key)
      for i in -4...4 {
        let y = 113 + CGFloat(i) * 19
        if i == 0 {
          circle(12, y, 6, key)
          circle(12, y, 3.6, light ? 0.86 : 0.2)
        } else {
          rect(7, y - 6, 10, 12, key, 3)
        }
      }
    case .note: rect(10, 2, 1.5, 231, key)
    case .keys: for y: CGFloat in [39, 84] { rect(126, y, 5, 35, key, 2.5) }
    case .pocket: rect(31, 4, 18, 2, key, 1)
    case .classic: break
    }
    c.clip(to: d.screen)
    c.translateBy(x: d.screen.minX, y: d.screen.minY)
    let u = d.screen.width / 100
    c.scaleBy(x: u, y: u)
    let h = d.screen.height / u
    rect(0, 0, 100, h, 0.93)
    // Keep the moon circular and extend the sky on tall displays.
    c.translateBy(x: 0, y: h - 134)
    func pine(_ x: CGFloat, _ y: CGFloat, _ height: CGFloat, _ tone: CGFloat) {
      rect(x - 1, y - height, 2, height, tone)
      for j in 0...3 {
        let top = y - height + CGFloat(j) * height * 0.18
        let w = height * (0.11 + CGFloat(j) * 0.032)
        path(tone, [x, top, x - w, top + height * 0.38, x + w, top + height * 0.38])
      }
    }
    func birds(_ x: CGFloat, _ y: CGFloat) {
      for i: CGFloat in [0, 1, 2] {
        let a = x + i * 13
        let b = y + (i == 1 ? -6 : 2 * i)
        path(0.26, [a, b, a + 4, b + 3, a + 9, b - 1], 1.7)
      }
    }
    switch scene {
    case 0:  // Lake
      circle(72, 32, 14, 0.63)
      path(0.77, [0, 54, 16, 66, 41, 42, 57, 60, 78, 48, 100, 60, 100, 85, 0, 85])
      path(0.48, [0, 48, 21, 65, 40, 69, 57, 80, 82, 65, 100, 54, 100, 84, 0, 84])
      path(0.26, [0, 80, 21, 86, 45, 100, 16, 100, 0, 106])
      for x: CGFloat in [5, 15, 25] { pine(x, 89 + x / 4, 46 - x, 0.16) }
      path(0.16, [58, 111, 84, 111, 78, 116, 62, 116])
      path(0.28, [70, 108, 70, 87, 82, 108])
      rect(58, 121, 19, 1.6, 0.55)
      birds(13, 29)
    case 1:  // Snow peaks
      circle(30, 37, 20, 0.74)
      path(0.60, [0, 89, 26, 57, 43, 68, 67, 20, 100, 80, 100, 134, 0, 134])
      path(0.99, [38, 78, 67, 20, 89, 61, 73, 49, 69, 62, 62, 47, 56, 61, 54, 54])
      path(0.31, [0, 80, 22, 95, 72, 75, 100, 82, 100, 134, 0, 134])
      for i in 0...8 {
        let x = CGFloat(i) * 13
        pine(x, 134, 26 + CGFloat((i * 17) % 31), 0.15)
      }
    case 2:  // Lighthouse
      rect(0, 89, 100, 45, 0.54)
      circle(27, 46, 18, 0.77)
      for j in 0...5 { rect(CGFloat(j % 3) * 9, 94 + CGFloat(j) * 6, 26, 2, 0.86) }
      path(0.2, [19, 134, 41, 105, 57, 97, 82, 99, 100, 81, 100, 134])
      path(0.23, [56, 102, 62, 45, 74, 45, 80, 102])
      path(0.96, [61, 95, 65, 48, 70, 48, 71, 95])
      rect(57, 40, 22, 5, 0.19)
      rect(61, 30, 14, 10, 0.35)
      rect(65, 32, 6, 7, 1)
      path(0.18, [57, 30, 68, 19, 79, 30])
      birds(5, 65)
    case 3:  // Pagoda
      circle(63, 45, 26, 0.76)
      path(0.62, [0, 81, 29, 65, 64, 80, 100, 59, 100, 134, 0, 134])
      path(0.23, [0, 115, 28, 101, 43, 90, 82, 87, 100, 74, 100, 134, 0, 134])
      rect(56, 24, 2, 70, 0.16)
      for i in 0...4 {
        let y = 37 + CGFloat(i) * 11
        let w = 10 + CGFloat(i) * 2.5
        path(0.16, [57 - w, y, 57, y - 8, 57 + w, y, 57 + w - 4, y + 3, 57 - w + 4, y + 3])
        rect(57 - w / 2, y, w, 12, 0.22)
        rect(55, y + 4, 4, 5, 0.93)
      }
      pine(89, 92, 49, 0.13)
      birds(6, 35)
    case 4:  // Dunes
      circle(67, 32, 15, 0.38)
      for i in 0...4 {
        var pts: [CGFloat] = [0, 135]
        for j in 0...50 {
          let x = CGFloat(j) * 2
          let y = 58 + CGFloat(i) * 15 + 10 * sin(x / 23 + CGFloat(i) * 1.7)
          pts += [x, y]
        }
        path(0.81 - CGFloat(i) * 0.14, pts + [100, 135])
      }
    default:  // Moonlit forest
      rect(0, 134 - h, 100, h, 0.35)
      circle(50, 51, 34, 0.97)
      for i in 0...8 { pine(CGFloat(i) * 13, 135, 52 + CGFloat((i * 19) % 35), 0.25) }
      pine(13, 137, 113, 0.10)
      pine(79, 138, 82, 0.12)
      pine(97, 138, 106, 0.13)
    }
  }
}

private struct ReaderAppearance: View {
  @AppStorage private var selection: String
  @AppStorage private var isWhite: Bool
  let editing: Bool
  let defaultShape: ReaderShape
  let defaultWhite: Bool
  let scene: Int
  init(device: Destination, scene: Int, editing: Bool = false) {
    self.scene = scene
    self.editing = editing
    let name = device.name.lowercased()
    let side = name.contains("ocean") || name.contains("掌阅")
    let pocket = name.contains("palma") || name.contains("口袋")
    if name.contains("n10") && !name.contains("mini") {
      defaultShape = .grip
    } else if name.contains("10.3") || name.contains("10寸") || name.contains("10英寸") {
      defaultShape = .note
    } else {
      defaultShape = pocket ? .pocket : side ? .keys : .classic
    }
    defaultWhite = side
    _selection = AppStorage(wrappedValue: "", "readerShape." + device.id)
    _isWhite = AppStorage(wrappedValue: side, "readerWhite." + device.id)
  }
  var body: some View {
    let shape = ReaderShape(rawValue: selection) ?? defaultShape
    if editing {
      NavigationLink {
        Form {
          Section("机身样式") {
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 14) {
              ForEach(ReaderShape.allCases, id: \.self) { item in
                Button {
                  selection = item.rawValue
                } label: {
                  VStack(spacing: 10) {
                    ReaderArtwork(shape: item, light: isWhite, scene: scene)
                    Text(item.rawValue).font(.subheadline).foregroundStyle(.primary)
                  }.padding(.vertical, 14).frame(maxWidth: .infinity)
                    .background(
                      Color.accentColor.opacity(shape == item ? 0.09 : 0),
                      in: RoundedRectangle(cornerRadius: 16)
                    )
                    .overlay(
                      RoundedRectangle(cornerRadius: 16).stroke(
                        shape == item ? Color.accentColor : Color.secondary.opacity(0.18),
                        lineWidth: shape == item ? 2 : 1))
                }.buttonStyle(.plain).accessibilityAddTraits(shape == item ? .isSelected : [])
              }
            }.padding(.vertical, 6)
          }
          Section("机身颜色") {
            Picker("机身颜色", selection: $isWhite) {
              Text("墨黑").tag(false)
              Text("雾白").tag(true)
            }.pickerStyle(.segmented)
          }
          Section {
            Button("恢复默认外观") {
              selection = ""
              isWhite = defaultWhite
            }
          } footer: {
            Text("仅改变这台阅读器在本机的显示样式。")
          }
        }.navigationTitle("阅读器外观").navigationBarTitleDisplayMode(.inline)
      } label: {
        HStack(spacing: 16) {
          ReaderArtwork(shape: shape, light: isWhite, scene: scene)
          VStack(alignment: .leading, spacing: 5) {
            Text("阅读器外观")
            Text(shape.rawValue + " · " + (isWhite ? "雾白" : "墨黑")).font(.subheadline)
              .foregroundStyle(.secondary)
          }
        }.padding(.vertical, 6)
      }
    } else {
      ReaderArtwork(shape: shape, light: isWhite, scene: scene)
    }
  }
}

private struct ReaderArtwork: View {
  let shape: ReaderShape
  let light: Bool
  let scene: Int
  var body: some View {
    Canvas { context, size in
      context.withCGContext { cg in ReaderScenes.draw(cg, size, shape, light, scene) }
    }
    .frame(width: 86, height: 102)
    .shadow(color: .black.opacity(0.15), radius: 3, y: 2)
    .accessibilityHidden(true)
  }
}
struct ReceiptRow: View {
  let row: Receipt
  var body: some View {
    HStack(spacing: 12) {
      let ext = (row.filename as NSString).pathExtension.uppercased()
      ZStack {
        Image(systemName: "doc.fill").font(.system(size: 36)).opacity(0.16)
        Text(String(ext.prefix(4))).font(.system(size: 9, weight: .bold)).offset(y: 6)
      }.foregroundStyle(ext == "PDF" ? Color.red : ext == "EPUB" ? Color.brown : Color.blue).frame(
        width: 34)
      VStack(alignment: .leading, spacing: 4) {
        Text(row.filename).font(.subheadline.weight(.medium)).lineLimit(1).truncationMode(.middle)
        Text(row.reader + " · " + sizeText(row.bytes)).font(.caption).foregroundStyle(.secondary)
          .lineLimit(1)
      }
      Spacer(minLength: 3)
      Text(
        row.date,
        format: Calendar.current.isDateInToday(row.date)
          ? .dateTime.hour().minute() : .dateTime.month().day()
      ).font(.caption2).foregroundStyle(.secondary)
    }.contentShape(Rectangle())
  }
}
struct ReaderTile: View {
  let device: Destination
  let scene: Int
  let title: String
  let selected: Bool, online: Bool, quick: Bool
  let space: (Int, Int)?
  let toggle: () -> Void, browse: () -> Void, more: () -> Void
  var body: some View {
    VStack(spacing: 0) {
      Button(action: toggle) {
        HStack(spacing: 14) {
          ReaderAppearance(device: device, scene: scene)
          VStack(alignment: .leading, spacing: 7) {
            Text(title).font(.headline).lineLimit(2).minimumScaleFactor(0.8)
            HStack(spacing: 5) {
              Circle().fill(online ? Color.green : Color.gray).frame(width: 7, height: 7)
              Text((online ? "在线" : "未连接") + (quick ? " · 直传" : "")).font(.caption)
                .foregroundStyle(.secondary)
            }
            if let (free, total) = space, online, total > 0 {
              Text("可用 " + sizeText(free) + " / " + sizeText(total)).font(.caption2)
                .foregroundStyle(.secondary).minimumScaleFactor(0.72).lineLimit(1)
              ProgressView(value: max(0, min(1, 1 - Double(free) / Double(total)))).tint(
                selected ? Color.blue : Color.gray)
            } else {
              Text(online ? "可发送文件" : "点按重新连接").font(.caption2).foregroundStyle(.secondary)
            }
          }.frame(maxWidth: .infinity, alignment: .leading)
          Image(systemName: selected ? "checkmark.circle.fill" : "circle").font(.title2)
            .foregroundStyle(selected ? Color.blue : Color.secondary.opacity(0.45)).frame(
              maxHeight: .infinity, alignment: .top)
        }.padding(16).contentShape(Rectangle())
      }.buttonStyle(.plain).accessibilityValue(selected ? "已选中" : "未选中")
      Divider().padding(.horizontal, 16)
      HStack {
        Button(action: browse) {
          Label("文件管理", systemImage: "folder").font(.subheadline.weight(.medium)).frame(
            minHeight: 44)
        }.disabled(!online)
        Spacer()
        Button(action: more) {
          Image(systemName: "ellipsis").font(.headline).foregroundStyle(.secondary).frame(
            width: 44, height: 44)
        }.accessibilityLabel("设备选项")
      }.padding(.leading, 16).padding(.trailing, 6)
    }.background(
      Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 24)
    )
    .overlay(
      RoundedRectangle(cornerRadius: 24).stroke(selected ? Color.blue : Color.clear, lineWidth: 1.7)
    )
  }
}
struct PairView: View {
  let r: Reader
  let finish: () -> Void
  @Environment(\.dismiss) var dismiss
  @ViewState var scan = false
  @ViewState var confirmed = false
  @ViewState var code = ""
  @ViewState var issue = ""
  @ViewState var busy = false
  func claim(_ digits: String) {
    guard !busy, digits.range(of: "^[0-9]{6}$", options: .regularExpression) != nil else { return }
    busy = true
    issue = ""
    code = ""
    let device = UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone"
    Task {
      defer { busy = false }
      do {
        let result = try await call(
          URL(string: "https://\(r.ip):8788/pair")!, r.id,
          ["X-Pair-Code": digits, "X-Client": device], Data())
        guard let token = result["token"] as? String, token.count == 43 else {
          throw Problem("配对失败")
        }
        _ = try credential(r.id, token)
        finish()
      } catch { issue = error.localizedDescription }
    }
  }
  func scanned(_ raw: String) {
    scan = false
    if let ticket = PairTicket(raw) {
      guard ticket.fingerprint == r.id, ticket.address == r.ip else {
        issue = "二维码与所选阅读器不一致。"
        return
      }
      claim(ticket.digits)
      return
    }
    let parts = raw.components(separatedBy: ":")
    guard
      (parts.count == 5 && parts[0] == "ES2" && !r.publicID.isEmpty && parts[2] == r.publicID)
        || (parts.count == 4 && parts[0] == "ES1" && parts[2] == r.id),
      parts[3].range(of: "^[0-9]{6}$", options: .regularExpression) != nil
    else {
      issue = raw.isEmpty ? "相机不可用，请改用配对码。" : "二维码与所选阅读器不匹配，未发送配对码。"
      return
    }
    claim(parts[3])
  }
  var body: some View {
    NavigationStack {
      Form {
        Section { Text("在 \(r.name) 上点「添加设备」。") }
        if DataScannerViewController.isSupported && DataScannerViewController.isAvailable {
          Button {
            scan = true
          } label: {
            Label("扫描阅读器二维码", systemImage: "qrcode.viewfinder")
          }
        }
        Section("用六位码配对") {
          Text("请与阅读器上显示的完整证书指纹核对。")
          Text(r.id).font(.system(.footnote, design: .monospaced)).textSelection(.enabled)
          Toggle("指纹一致", isOn: $confirmed)
          TextField("六位配对码", text: $code).keyboardType(.numberPad).textContentType(.oneTimeCode)
          Button("完成配对") { claim(code) }.disabled(
            !confirmed || code.range(of: "^[0-9]{6}$", options: .regularExpression) == nil)
        }
        if busy { ProgressView() }
        if !issue.isEmpty { Text(issue).foregroundStyle(.red) }
      }.disabled(busy).interactiveDismissDisabled(busy)
        .navigationTitle("添加阅读器").navigationBarTitleDisplayMode(.inline)
        .toolbar { Button("取消") { dismiss() }.disabled(busy) }
        .fullScreenCover(isPresented: $scan) {
          NavigationStack { Scan(result: scanned).toolbar { Button("取消") { scan = false } } }
        }
    }
  }
}

struct SavePanel: UIViewControllerRepresentable {
  let url: URL
  func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
    UIDocumentPickerViewController(forExporting: [url], asCopy: true)
  }
  func updateUIViewController(_ controller: UIDocumentPickerViewController, context: Context) {}
}
struct LibraryView: View {
  let r: Reader
  @ViewState var title = ""
  @ViewState var label = ""
  @ViewState var mounted = false
  @ViewState var manager = false
  @ViewState var path = ""
  @ViewState var entries = [Entry]()
  @ViewState var capacity = ""
  @ViewState var issue = ""
  @ViewState var report = ""
  @ViewState var busy = false
  @ViewState var progress = ""
  @ViewState var picker = false
  @ViewState var target: String?
  @ViewState var edit = false
  @ViewState var oldName = ""
  @ViewState var name = ""
  @ViewState var trash = ""
  @ViewState var clipboard = ""
  @ViewState var copyMode = false
  @ViewState var export: Export?
  @ViewState var cleanup: URL?
  @ViewState var ascending = true
  @ViewState var search = ""
  let bin = "EinkSend Trash"
  var inBin: Bool { path == bin || path.hasPrefix(bin + "/") }
  var parent: String { path.split(separator: "/").dropLast().joined(separator: "/") }
  func perform(_ operation: @escaping @MainActor (String) async throws -> Void) {
    guard !busy else { return }
    busy = true
    issue = ""
    progress = "正在连接…"
    Task { @MainActor in
      defer {
        busy = false
        progress = ""
      }
      do {
        guard let key = try credential(r.id) else { throw Problem("请返回重新配对。") }
        try await operation(key)
      } catch { issue = error.localizedDescription }
    }
  }
  func listing(_ dir: String, _ key: String) async throws {
    let result = try await call(
      URL(string: "https://\(r.ip):8788/files/list")!, r.id,
      ["X-EinkMate-Token": key, "X-Path": encoded(dir)])
    guard let list = result["items"] as? [[String: Any]] else { throw Problem("目录读取失败") }
    entries = list.compactMap(Entry.init).sorted { a, b in
      a.dir != b.dir ? a.dir : a.name.localizedStandardCompare(b.name) == .orderedAscending
    }
    if let free = result["free"] as? Int, let total = result["total"] as? Int {
      capacity = "可用 \(sizeText(free)) / \(sizeText(total))"
    }
    path = dir
    search = ""
  }
  func reload() {
    perform { key in
      let info = try await call(r.health, r.id, ["X-EinkMate-Token": key])
      title = info["device"] as? String ?? r.name
      label = info["client"] as? String ?? ""
      manager = info["manager"] as? Bool == true
      do {
        try Options.record(r, title)
      } catch { issue = error.localizedDescription }
      #if ES_FILES
        if let domains = try? await NSFileProviderManager.domains() {
          mounted = domains.contains { $0.identifier.rawValue == r.id }
        }
      #endif
      if manager {
        try await listing(path, key)
      } else {
        entries = []
        capacity = ""
      }
    }
  }
  func change(_ op: String, _ from: String, _ to: String? = nil) {
    perform { key in
      var h = ["X-EinkMate-Token": key, "X-Path": encoded(from)]
      if let to = to { h["X-Target"] = encoded(to) }
      let result = try await call(URL(string: "https://\(r.ip):8788/files/\(op)")!, r.id, h, Data())
      guard result["ok"] as? Bool == true else { throw Problem("阅读器未确认操作，请刷新。") }
      clipboard = ""
      try await listing(path, key)
    }
  }
  func send(_ urls: [URL]) {
    let destination = target
    perform { key in
      var results = [String]()
      for url in urls {
        progress = "正在校验 " + url.lastPathComponent
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
          let saved = try await transfer(
            url, r.ip, r.id, key, destination.map(encoded), UUID().uuidString, "rename", true
          ) { offset, total in
            progress =
              url.lastPathComponent + " · "
              + String(Int(100 * Double(offset) / Double(max(1, total)))) + "%"
          }
          results.append("已保存到 " + saved)
        } catch { results.append(url.lastPathComponent + " · " + error.localizedDescription) }
        report = results.joined(separator: "\n")
      }
      if manager { try await listing(path, key) }
    }
  }
  func select(_ item: Entry) {
    let full = join(path, item.name)
    perform { key in
      if item.dir {
        try await listing(full, key)
      } else {
        progress = "正在下载 " + item.name
        let saved = try await fetch(r, key, full, item)
        cleanup = saved.deletingLastPathComponent()
        export = Export(url: saved)
      }
    }
  }
  @ViewBuilder func row(_ item: Entry) -> some View {
    HStack {
      Button {
        select(item)
      } label: {
        HStack(spacing: 12) {
          Image(systemName: item.dir ? "folder.fill" : "doc").font(.title3).foregroundStyle(.blue)
          Text(path.isEmpty && item.name == bin ? "回收站" : item.name).lineLimit(2)
            .multilineTextAlignment(.leading)
          Spacer()
          if !item.dir { Text(sizeText(item.size)).font(.caption).foregroundStyle(.secondary) }
        }.contentShape(Rectangle())
      }.buttonStyle(.plain)
      if !(path.isEmpty && item.name == bin) {
        Menu {
          if !item.dir { Button("保存到文件") { select(item) } }
          Button("移动到…") {
            clipboard = join(path, item.name)
            copyMode = false
          }
          Button("复制到…") {
            clipboard = join(path, item.name)
            copyMode = true
          }
          if !inBin {
            Button("重命名") {
              oldName = item.name
              name = item.name
              edit = true
            }
            Button("移至回收站", role: .destructive) { trash = item.name }
          }
        } label: {
          Image(systemName: "ellipsis.circle").frame(width: 36, height: 36)
        }
        .accessibilityLabel("更多操作，" + item.name)
      }
    }
  }
  @ViewBuilder var files: some View {
    Section {
      if !path.isEmpty {
        Button {
          let dest = parent
          perform { try await listing(dest, $0) }
        } label: {
          Label("上一级", systemImage: "arrow.turn.up.left")
        }
      }
      if !clipboard.isEmpty {
        Text(clipboard).font(.caption)
        if !inBin {
          Button(copyMode ? "复制到这里" : "移动到这里") {
            let filename = String(clipboard.split(separator: "/").last ?? "")
            change(copyMode ? "copy" : "move", clipboard, join(path, filename))
          }
        }
        Button("取消选择") { clipboard = "" }
      }
      HStack {
        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
        TextField("搜索当前目录", text: $search)
        Button {
          ascending.toggle()
        } label: {
          Label("名称", systemImage: ascending ? "arrow.up" : "arrow.down").font(.caption)
        }.buttonStyle(.borderless)
      }
      if entries.isEmpty { Text("空文件夹").foregroundStyle(.secondary) }
      ForEach(
        (ascending ? entries : Array(entries.reversed())).filter {
          search.isEmpty || $0.name.localizedCaseInsensitiveContains(search)
        }
      ) { item in row(item) }
    } header: {
      Text("内部存储 / " + path).textCase(nil)
    }
  }
  @ViewBuilder var bottomBar: some View {
    if busy {
      HStack {
        ProgressView()
        Text(progress).lineLimit(2)
      }.padding().frame(maxWidth: .infinity).background(.regularMaterial)
    } else if manager && !inBin {
      HStack {
        Spacer()
        Button(action: {
          oldName = ""
          name = ""
          edit = true
        }) { Label("新建文件夹", systemImage: "folder.badge.plus") }
        Spacer()
        Button(action: {
          target = path
          picker = true
        }) { Label("上传到这里", systemImage: "square.and.arrow.up") }
        Spacer()
      }.font(Font.subheadline.weight(.medium)).frame(height: 54)
        .floatingBar().padding(.horizontal, 18).padding(.vertical, 6)
    } else if !manager {
      Button {
        target = nil
        picker = true
      } label: {
        Label("选择文件发送", systemImage: "paperplane.fill").frame(maxWidth: .infinity).padding(8)
      }
      .buttonStyle(.borderedProminent).buttonBorderShape(.capsule).padding()
    }
  }
  var browserContent: some View {
    List {
      if !report.isEmpty { Text(report).font(.footnote).textSelection(.enabled) }
      if !capacity.isEmpty { Text(capacity).font(.subheadline).foregroundStyle(.secondary) }
      if manager {
        files
      } else if !label.isEmpty {
        Section("文件管理") { Text("请在阅读器的「已授权设备」里选择「\(label)」，允许文件管理后点刷新。") }
      }
    }
    .navigationTitle(
      path.isEmpty
        ? (title.isEmpty ? r.name : title) : String(path.split(separator: "/").last ?? "")
    )
    .navigationBarTitleDisplayMode(.inline)
    .toolbar {
      Button {
        reload()
      } label: {
        Image(systemName: "arrow.clockwise")
      }.accessibilityLabel("刷新")
    }
    .disabled(busy)
    .navigationBarBackButtonHidden(busy)
    .safeAreaInset(edge: .bottom) { bottomBar }
  }
  var body: some View {
    browserContent
      .onAppear { if title.isEmpty { reload() } }
      .fileImporter(
        isPresented: $picker, allowedContentTypes: [.item], allowsMultipleSelection: true
      ) { result in
        switch result {
        case .success(let files): send(files)
        case .failure(let error): issue = error.localizedDescription
        }
      }
      .sheet(
        item: $export,
        onDismiss: {
          if let dir = cleanup {
            try? FileManager.default.removeItem(at: dir)
            cleanup = nil
          }
        }
      ) { item in SavePanel(url: item.url) }
      .alert(oldName.isEmpty ? "新建文件夹" : "重命名", isPresented: $edit) {
        TextField("名称", text: $name)
        Button("取消", role: .cancel) {}
        Button("确定") {
          if oldName.isEmpty {
            change("mkdir", join(path, name))
          } else {
            change("move", join(path, oldName), join(path, name))
          }
        }.disabled(!valid(name) || name == oldName)
      }
      .alert(
        "移至阅读器回收站？", isPresented: Binding(get: { !trash.isEmpty }, set: { if !$0 { trash = "" } })
      ) {
        Button("取消", role: .cancel) {}
        Button("移至回收站", role: .destructive) {
          if !trash.isEmpty { change("trash", join(path, trash)) }
        }
      } message: {
        Text(trash)
      }
      .alert("操作未完成", isPresented: Binding(get: { !issue.isEmpty }, set: { if !$0 { issue = "" } }))
    {
      Button("好") { issue = "" }
    } message: {
      Text(issue)
    }
  }
}

private struct QuickSendSettings: View {
  @Environment(\.dismiss) private var dismiss
  let readers: [Destination]
  let online: Set<String>
  let aliases: [String: String]
  let saved: (Options) -> Void
  @ViewState private var automatic = false
  @ViewState private var selection = Set<String>()
  @ViewState private var loaded = false
  @ViewState private var failure = ""

  var body: some View {
    Form {
      Section {
        Toggle("一键直传", isOn: $automatic)
          .disabled(!loaded || readers.isEmpty)
      } footer: {
        Text(
          automatic
            ? "从系统分享菜单点 EinkSend，文件会直接发给勾选的每台阅读器。首页的勾选不受影响。"
            : "每次分享时手动勾选一台或多台阅读器，确认后发送。")
      }
      if readers.isEmpty {
        Text("请先添加阅读器。").foregroundStyle(.secondary)
      } else if automatic {
        Section {
          ForEach(readers) { d in
            Button {
              if !selection.insert(d.id).inserted { selection.remove(d.id) }
            } label: {
              HStack(spacing: 12) {
                Image(systemName: selection.contains(d.id) ? "checkmark.circle.fill" : "circle")
                  .foregroundStyle(selection.contains(d.id) ? Color.accentColor : Color.secondary)
                VStack(alignment: .leading, spacing: 4) {
                  Text(aliases[d.id] ?? d.name).foregroundStyle(.primary)
                  Text((online.contains(d.id) ? "在线" : "未连接") + " · " + String(d.id.prefix(6)))
                    .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
              }.contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityAddTraits(
              selection.contains(d.id) ? .isSelected : [])
          }
        } header: {
          Text("默认阅读器 · 已选 \(selection.count) 台")
        } footer: {
          Text("可以选择暂时离线的阅读器。发送时若有设备未收到，可在分享面板单独重试。")
        }
      }
      if !failure.isEmpty { Text(failure).foregroundStyle(.red) }
    }
    .navigationTitle("一键直传").navigationBarTitleDisplayMode(.inline)
    .toolbar {
      ToolbarItem(placement: .confirmationAction) {
        Button("保存") {
          do {
            let fresh = try Options.saveTargets(automatic ? selection : [])
            saved(fresh)
            dismiss()
          } catch { failure = error.localizedDescription }
        }.disabled(!loaded || (automatic && selection.isEmpty))
      }
    }
    .onAppear {
      guard !loaded else { return }
      do {
        let current = try Options.read()
        selection = current.quickTargets
        automatic = !selection.isEmpty
        loaded = true
      } catch { failure = error.localizedDescription }
    }
  }
}
