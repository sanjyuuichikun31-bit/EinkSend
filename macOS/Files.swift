import CryptoKit
import SwiftUI

private func encoded(_ path: String) -> String { Data(("/" + path).utf8).base64EncodedString() }
private func joined(_ dir: String, _ name: String) -> String {
  dir.isEmpty ? name : dir + "/" + name
}
private func bytes(_ n: Int64) -> String {
  ByteCountFormatter.string(fromByteCount: n, countStyle: .file)
}
struct Item: Decodable, Identifiable {
  let name: String, dir: Bool, size: Int64, modified: Int64
  var id: String { name }
}
struct Listing: Decodable { let free: Int64, total: Int64, items: [Item], bookFolder: String? }
@MainActor final class LibraryModel: ObservableObject {
  var address = "", pin = "", key = ""
  @Published var path = ""
  @Published var items: [Item] = []
  @Published var bookFolder: String?
  @Published var capacity = ""
  @Published var message = ""
  @Published var busy = false
  @Published var ready = false
  @Published var clip: (action: String, path: String, name: String)?
  @Published var search = ""
  @Published var sort = "名称"
  var visible: [Item] {
    items.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) }.sorted {
      a, b in
      if a.dir != b.dir { return a.dir }
      if sort == "大小" && a.size != b.size { return a.size > b.size }
      if sort == "日期" && a.modified != b.modified { return a.modified > b.modified }
      return a.name.localizedStandardCompare(b.name) == .orderedAscending
    }
  }
  let bin = "EinkSend Trash"
  var inBin: Bool { path == bin || path.hasPrefix(bin + "/") }
  func run(_ job: @escaping () async throws -> Void) {
    guard !busy else { return }
    busy = true
    message = ""
    Task { @MainActor in
      defer { busy = false }
      do { try await job() } catch { message = error.localizedDescription }
    }
  }
  func endpoint(_ action: String) -> URL {
    URL(string: "https://" + address + ":8788/files/" + action)!
  }
  func headers(_ path: String) -> [String: String] {
    ["X-EinkMate-Token": key, "X-Path": encoded(path)]
  }
  func refresh(_ folder: String) async throws {
    let response = try await call(endpoint("list"), pin, headers(folder))
    let listing = try JSONDecoder().decode(
      Listing.self, from: JSONSerialization.data(withJSONObject: response))
    items = listing.items.sorted { a, b in
      a.dir != b.dir ? a.dir : a.name.localizedStandardCompare(b.name) == .orderedAscending
    }
    bookFolder = listing.bookFolder
    capacity = "可用 " + bytes(listing.free) + " / " + bytes(listing.total)
    if path != folder { search = "" }
    path = folder
    ready = true
  }
  func browse(_ folder: String) { run { [self] in try await refresh(folder) } }
  func setBooks(_ folder: String) {
    run { [self] in
      let result = try await call(endpoint("books"), pin, headers(folder), Data())
      guard result["ok"] as? Bool == true, result["bookFolder"] as? String == folder else {
        throw Problem("阅读器未确认设置，请刷新。")
      }
      bookFolder = folder
      message = "已设置本机的快速传书目录，已有文件保持原位。"
    }
  }
  func mutate(_ action: String, _ source: String, _ dest: String? = nil) {
    run { [self] in
      var h = headers(source)
      if let dest = dest { h["X-Target"] = encoded(dest) }
      let result = try await call(endpoint(action), pin, h, Data())
      guard result["ok"] as? Bool == true else { throw Problem("设备未确认操作") }
      clip = nil
      search = ""
      do {
        try await refresh(path)
        message = action == "trash" ? "已移入回收站，可移动到其他目录恢复。" : "操作完成"
      } catch {
        items = []
        ready = false
        throw Problem("操作已完成，请刷新目录。")
      }
    }
  }
  func prompt(_ item: Item? = nil) {
    let alert = NSAlert()
    alert.messageText = item == nil ? "新建文件夹" : "重命名"
    let field = NSTextField(string: item?.name ?? "")
    field.frame = NSRect(x: 0, y: 0, width: 300, height: 26)
    alert.accessoryView = field
    alert.window.initialFirstResponder = field
    alert.addButton(withTitle: "确定")
    alert.addButton(withTitle: "取消")
    guard alert.runModal() == .alertFirstButtonReturn else { return }
    let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !name.isEmpty, !name.hasPrefix("."), !name.contains("/"), !name.contains("\\"),
      name.utf8.count <= 200
    else {
      message = "请使用有效名称，不能包含斜杠或以点开头。"
      return
    }
    if let item = item {
      mutate("move", joined(path, item.name), joined(path, name))
    } else {
      mutate("mkdir", joined(path, name))
    }
  }
  func trash(_ item: Item) {
    let alert = NSAlert()
    alert.messageText = "将「" + item.name + "」移入回收站？"
    alert.informativeText = "文件仍占用阅读器空间，可在回收站里选择移动来恢复。"
    alert.addButton(withTitle: "取消")
    alert.addButton(withTitle: "移入回收站")
    if alert.runModal() == .alertSecondButtonReturn { mutate("trash", joined(path, item.name)) }
  }
  func download(_ item: Item) {
    let panel = NSSavePanel()
    panel.nameFieldStringValue = item.name
    guard panel.runModal() == .OK, let dest = panel.url else { return }
    run { [self] in
      message = "正在下载 " + item.name
      let tls = TLS(pin)
      let client = session(tls)
      defer { client.invalidateAndCancel() }
      var req = URLRequest(url: endpoint("download"))
      req.allHTTPHeaderFields = headers(joined(path, item.name))
      let (file, response) = try await client.download(for: req)
      defer { try? FileManager.default.removeItem(at: file) }
      guard tls.actual == pin, let http = response as? HTTPURLResponse, http.statusCode == 200,
        let sha = http.value(forHTTPHeaderField: "X-EinkMate-SHA256")
      else { throw Problem("下载失败，请刷新目录并检查授权。") }
      try await Task.detached {
        let input = try FileHandle(forReadingFrom: file)
        defer { try? input.close() }
        var hash = SHA256()
        while let chunk = try input.read(upToCount: 1024 * 1024), !chunk.isEmpty {
          hash.update(data: chunk)
        }
        guard hash.finalize().map({ String(format: "%02x", $0) }).joined() == sha.lowercased()
        else { throw Problem("文件校验失败，未保存。") }
        try FileManager.default.copyItem(at: file, to: dest)
      }.value
      message = "已校验并下载 " + item.name
    }
  }
  func upload() {
    let panel = NSOpenPanel()
    panel.allowsMultipleSelection = true
    if panel.runModal() == .OK { uploadMany(panel.urls) }
  }
  func uploadMany(_ urls: [URL]) {
    guard ready, !inBin, !busy else { return }
    run { [self] in
      var count = 0
      do {
        for file in urls {
          message = "正在上传 " + file.lastPathComponent
          _ = try await uploadFile(file, address, pin, key, encoded(path))
          count += 1
        }
        search = ""
        try await refresh(path)
        message = "已上传并校验 " + String(count) + " 项"
      } catch {
        let reason = error.localizedDescription
        try? await refresh(path)
        message = "已完成 " + String(count) + " 项 · " + reason
      }
    }
  }
}
struct FilesView: View {
  let ip: String, pin: String, token: String, label: String
  @StateObject var m = LibraryModel()
  @Environment(\.dismiss) var dismiss
  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Label("内部存储 · " + ip, systemImage: "externaldrive").font(.title2.bold())
        Text(label).foregroundStyle(.secondary)
        Spacer()
        Text(m.capacity).font(.callout)
        Button("完成") { NSApp.keyWindow?.close() }.keyboardShortcut(.cancelAction)
      }
      HStack {
        Text("/" + m.path).lineLimit(1).truncationMode(.middle).help(m.path)
        Spacer()
        Picker("排序", selection: $m.sort) {
          Text("名称").tag("名称")
          Text("大小").tag("大小")
          Text("日期").tag("日期")
        }.frame(width: 128)
        TextField("在当前目录搜索", text: $m.search).frame(width: 165)
      }
      if let folder = m.bookFolder {
        HStack {
          Label("收书目录", systemImage: "books.vertical")
          Text("/" + folder).lineLimit(1).truncationMode(.middle).help("/" + folder)
          Spacer()
          Button(folder == m.path ? "已是收书目录" : "设为收书目录") { m.setBooks(m.path) }
            .disabled(!m.ready || m.inBin || folder == m.path)
          Button("恢复默认") { m.setBooks("Books/EinkSend") }.disabled(folder == "Books/EinkSend")
        }.font(.callout)
      } else if m.ready {
        Text("要自定义收书目录，请先发送接收端更新并在阅读器上覆盖安装。").foregroundStyle(.secondary)
      }
      if let c = m.clip {
        HStack {
          Text((c.action == "copy" ? "复制  " : "移动  ") + c.name).lineLimit(1)
          Spacer()
          Button("取消") { m.clip = nil }
          Button("粘贴到此处") { m.mutate(c.action, c.path, joined(m.path, c.name)) }
            .disabled(!m.ready || m.inBin || joined(m.path, c.name) == c.path)
        }
      }
      List(m.visible) { item in
        HStack {
          Button {
            if item.dir { m.browse(joined(m.path, item.name)) } else { m.download(item) }
          } label: {
            Label(item.name, systemImage: item.dir ? "folder.fill" : "doc").lineLimit(1)
              .truncationMode(.middle)
          }.buttonStyle(.plain).help(item.dir ? "打开 " + item.name : "下载 " + item.name)
          Spacer()
          Text(item.dir ? "文件夹" : bytes(item.size)).foregroundStyle(.secondary)
          Text(Date(timeIntervalSince1970: Double(item.modified) / 1000), style: .date)
            .foregroundStyle(.secondary).frame(width: 112, alignment: .trailing)
          Menu("操作") {
            if !item.dir { Button("下载到 Mac…") { m.download(item) } }
            Button("复制") { m.clip = ("copy", joined(m.path, item.name), item.name) }
            Button("移动") { m.clip = ("move", joined(m.path, item.name), item.name) }
            Button("重命名…") { m.prompt(item) }
            if !m.inBin { Button("移入回收站…") { m.trash(item) } }
          }.frame(width: 70).disabled(m.path.isEmpty && item.name == m.bin)
        }.padding(.vertical, 4)
      }.listStyle(.bordered).dropDestination(for: URL.self) { urls, _ in
        guard m.ready, !m.inBin, !m.busy else { return false }
        m.uploadMany(urls)
        return true
      }.overlay {
        if m.ready && m.items.isEmpty { Text("空文件夹").foregroundStyle(.secondary) }
      }
      HStack {
        if m.busy { ProgressView().controlSize(.small) }
        Text(
          m.message.isEmpty ? "共 " + String(m.items.count) + " 项   ·   点按文件下载，点按文件夹打开" : m.message
        ).lineLimit(3).textSelection(.enabled)
      }.font(.callout)
    }.padding(22).frame(width: 740, height: 570).disabled(m.busy).interactiveDismissDisabled(m.busy)
      .toolbar {
        ToolbarItemGroup(placement: .navigation) {
          Button {
            m.browse("")
          } label: {
            Label("根目录", systemImage: "house")
          }.help("根目录").disabled(m.busy)
          Button {
            m.browse(m.path.split(separator: "/").dropLast().joined(separator: "/"))
          } label: {
            Label("上一级", systemImage: "chevron.up")
          }.help("上一级").disabled(m.busy || m.path.isEmpty)
        }
        ToolbarItemGroup(placement: .primaryAction) {
          Button {
            m.browse(m.path)
          } label: {
            Label("刷新", systemImage: "arrow.clockwise")
          }.help("刷新").disabled(m.busy)
          Button {
            m.browse(m.bin)
          } label: {
            Label("回收站", systemImage: "trash")
          }.help("回收站").disabled(m.busy || !m.ready)
          Button {
            m.prompt()
          } label: {
            Label("新建文件夹", systemImage: "folder.badge.plus")
          }.help("新建文件夹").disabled(m.busy || !m.ready || m.inBin)
          Button {
            m.upload()
          } label: {
            Label("上传到此处", systemImage: "arrow.up.doc")
          }.help("上传到此处").disabled(m.busy || !m.ready || m.inBin)
        }
      }
      .onAppear {
        m.address = ip
        m.pin = pin
        m.key = token
        m.browse("")
      }
  }
}
