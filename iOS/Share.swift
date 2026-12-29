import SwiftUI
import UniformTypeIdentifiers

final class ShareExtension: UIViewController {
  override func viewDidLoad() {
    super.viewDidLoad()
    guard let context = extensionContext else { return }
    let providers = context.inputItems.compactMap { $0 as? NSExtensionItem }.flatMap {
      $0.attachments ?? []
    }
    let host = UIHostingController(
      rootView: ShareView(
        providers: providers,
        close: { [weak context] in context?.completeRequest(returningItems: nil) }))
    addChild(host)
    host.view.frame = view.bounds
    host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    view.addSubview(host.view)
    host.didMove(toParent: self)
  }
}
func stage(_ provider: NSItemProvider, _ directory: URL) async throws -> URL {
  let types = provider.registeredTypeIdentifiers.compactMap { UTType($0) }
  if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
    do {
      return try await withCheckedThrowingContinuation { continuation in
        provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) {
          value, error in
          do {
            let file =
              (value as? URL)
              ?? (value as? Data).flatMap { URL(dataRepresentation: $0, relativeTo: nil) }
            guard let file = file, file.isFileURL, valid(file.lastPathComponent) else {
              throw Problem("无法读取文件地址")
            }
            let access = file.startAccessingSecurityScopedResource()
            defer { if access { file.stopAccessingSecurityScopedResource() } }
            let info = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard info.isRegularFile == true, info.isSymbolicLink != true else {
              throw Problem("仅支持普通文件")
            }
            let dest = directory.appendingPathComponent(file.lastPathComponent)
            try FileManager.default.copyItem(at: file, to: dest)
            continuation.resume(returning: dest)
          } catch { continuation.resume(throwing: error) }
        }
      }
    } catch { if types.count == 1 { throw error } }
  }
  guard let type = types.first(where: { $0.conforms(to: .data) && !$0.conforms(to: .url) }) else {
    throw Problem("请从「文件」中分享实际文件。")
  }
  let suggested = provider.suggestedName
  return try await withCheckedThrowingContinuation { continuation in
    provider.loadFileRepresentation(forTypeIdentifier: type.identifier) { url, error in
      do {
        guard let url = url else { throw error ?? Problem("无法读取分享的文件。") }
        let info = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard info.isRegularFile == true, info.isSymbolicLink != true else {
          throw Problem("仅支持普通文件。")
        }
        var name = suggested ?? url.lastPathComponent
        if !valid(name) { name = url.lastPathComponent }
        let ext =
          url.pathExtension.isEmpty ? (type.preferredFilenameExtension ?? "") : url.pathExtension
        if !ext.isEmpty
          && (name as NSString).pathExtension.caseInsensitiveCompare(ext) != .orderedSame
        {
          name += "." + ext
        }
        guard valid(name) else { throw Problem("文件名不可用。") }
        let dest = directory.appendingPathComponent(name)
        try FileManager.default.copyItem(at: url, to: dest)
        continuation.resume(returning: dest)
      } catch { continuation.resume(throwing: error) }
    }
  }
}
typealias ShareState<T> = SwiftUI.State<T>
struct ShareView: View {
  let providers: [NSItemProvider]
  let close: () -> Void
  @ShareState var options = Options()
  @ShareState var selected = Set<String>()
  @ShareState var remember = false
  @ShareState var began = false
  @ShareState var sending = false
  @ShareState var finished = false
  @ShareState var started = false
  @ShareState var message = ""
  @ShareState var percent: Double = 0
  @ShareState var task: Task<Void, Never>?
  @ShareState var batch = ShareBatch()
  @ShareState var failures = [String: String]()
  @ShareState var activeID: String?
  @ShareState var progressID: String?
  var targets: [Destination] {
    options.destinations.filter { selected.contains($0.id) }
  }
  var body: some View {
    NavigationStack {
      Form {
        Section {
          Label("\(providers.count) 个文件", systemImage: "doc.on.doc")
          if let first = providers.first?.suggestedName {
            Text(first).lineLimit(2).font(.subheadline).foregroundStyle(.secondary)
          }
        }
        if !options.destinations.isEmpty {
          Section("发送至 · 已选 \(selected.count) 台") {
            ForEach(started ? targets : options.destinations) { d in
              Button {
                if !selected.insert(d.id).inserted { selected.remove(d.id) }
              } label: {
                HStack(spacing: 12) {
                  Image(systemName: selected.contains(d.id) ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(selected.contains(d.id) ? Color.accentColor : Color.secondary)
                  VStack(alignment: .leading, spacing: 4) {
                    Text(d.title)
                    if started {
                      Text(stateText(d)).font(.caption)
                        .foregroundStyle(failures[d.id] == nil ? Color.secondary : Color.red)
                    }
                  }
                  Spacer()
                }.contentShape(Rectangle())
              }.buttonStyle(.plain).disabled(started)
                .accessibilityAddTraits(selected.contains(d.id) ? .isSelected : [])
            }
          }
          if !started {
            Section {
              Toggle("以后直接发送到所选设备", isOn: $remember)
              Button("发送") { start() }.disabled(selected.isEmpty)
            } footer: {
              if remember { Text("全部发送成功后生效，可在 EinkSend 的「更多」中修改。") }
            }
          }
        }
        if sending { ProgressView(value: percent) }
        if !message.isEmpty { Text(message) }
        if started && !sending && !finished {
          Button("仅重试未完成的传输") { start() }
        }
      }
      .navigationTitle("EinkSend").navigationBarTitleDisplayMode(.inline)
      .toolbar {
        Button(sending ? "停止" : "完成") {
          if sending { task?.cancel() } else { close() }
        }
      }
    }.interactiveDismissDisabled(sending)
      .onAppear {
        guard !began else { return }
        began = true
        do {
          options = try Options.read()
          options.destinations.sort {
            $0.title.localizedStandardCompare($1.title) == .orderedAscending
          }
          guard !options.destinations.isEmpty else {
            message = "请先在 EinkSend 中连接阅读器。"
            return
          }
          selected = options.quickTargets
          if !selected.isEmpty { start() }
        } catch { message = error.localizedDescription }
      }
  }

  func stateText(_ d: Destination) -> String {
    let count = batch.next(d.id)
    let summary = "\(count)/\(providers.count)"
    if let reason = failures[d.id] { return summary + " · " + reason }
    if count == providers.count { return "已送达 · " + summary }
    if d.id == activeID { return "发送中 · " + summary }
    return sending ? "等待发送" : "未完成 · " + summary
  }

  @MainActor func start() {
    let recipients = targets
    guard !sending, !finished, !recipients.isEmpty else { return }
    guard !providers.isEmpty, providers.count <= 20 else {
      message = "请选择 1 至 20 个文件。"
      return
    }
    sending = true
    started = true
    failures.removeAll()
    let total = Double(recipients.count * providers.count)
    percent = Double(batch.completed.values.reduce(0, +)) / total
    task = Task { @MainActor in
      defer {
        sending = false
        activeID = nil
        progressID = nil
        task = nil
      }
      for dest in batch.remaining(recipients, count: providers.count) {
        if Task.isCancelled { break }
        activeID = dest.id
        message = "正在连接 " + dest.name
        do {
          let key = try await dest.connect()
          for i in batch.next(dest.id)..<providers.count {
            try Task.checkCancellation()
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent(
              UUID().uuidString)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: dir) }
            let file = try await stage(providers[i], dir)
            try Task.checkCancellation()
            message = dest.name + " · " + file.lastPathComponent
            let id = batch.taskID(for: dest.id, count: providers.count)
            progressID = id
            let before = Double(batch.completed.values.reduce(0, +))
            _ = try await transfer(file, dest.ip, dest.id, key, nil, id, "rename", true) {
              n, size in
              DispatchQueue.main.async {
                guard progressID == id else { return }
                percent = (before + Double(n) / Double(max(1, size))) / total
              }
            }
            progressID = nil
            batch.confirm(dest.id)
            percent = (before + 1) / total
          }
        } catch {
          progressID = nil
          if Task.isCancelled { break }
          failures[dest.id] = error.localizedDescription
        }
      }
      let left = batch.remaining(recipients, count: providers.count).count
      if left > 0 {
        message = (Task.isCancelled ? "已停止。" : "") + "还有 \(left) 台未完成。请检查接收状态后重试。"
        return
      }
      finished = true
      if remember {
        do { try Options.saveTargets(selected) } catch {
          message = "文件已送达，但无法保存直传设置：" + error.localizedDescription
          return
        }
      }
      message = "已将 \(providers.count) 个文件发送至 \(recipients.count) 台阅读器"
      try? await Task.sleep(nanoseconds: 1_000_000_000)
      if !Task.isCancelled { close() }
    }
  }
}
