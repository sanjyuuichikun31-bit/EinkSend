import ServiceManagement
import SwiftUI
import UserNotifications

extension View {
  @ViewBuilder func readerControl(primary: Bool = false) -> some View {
    if #available(macOS 26.0, *) {
      if primary {
        self.buttonStyle(.glassProminent).tint(.blue).buttonBorderShape(
          .roundedRectangle(radius: 21))
      } else {
        self.buttonStyle(.glass).buttonBorderShape(.roundedRectangle(radius: 18))
      }
    } else if primary {
      self.buttonStyle(.borderedProminent)
    } else {
      self.buttonStyle(.bordered)
    }
  }
  @ViewBuilder func controlBar() -> some View {
    if #available(macOS 26.0, *) {
      self.buttonStyle(.plain).padding(.horizontal, 5).padding(.vertical, 3)
        .glassEffect(.regular.interactive(), in: .capsule)
    } else {
      self.buttonStyle(.borderless)
    }
  }
}
extension Model {
  func show(_ tab: String = "设备管理") {
    dismissPopover?()
    page = tab
    if settings == nil {
      let w = NSWindow(contentViewController: NSHostingController(rootView: SettingsPanel(m: self)))
      w.toolbarStyle = .unified
      w.title = "EinkSend 设置"
      w.isReleasedWhenClosed = false
      w.center()
      settings = w
    }
    NSApp.activate(ignoringOtherApps: true)
    settings?.makeKeyAndOrderFront(nil)
  }
  func manage(_ id: String) {
    guard let l = links[id] else {
      message = "阅读器离线"
      return
    }
    dismissPopover?()
    management = false
    let w = NSWindow(
      contentViewController: NSHostingController(
        rootView: FilesView(ip: l.ip, pin: id, token: l.key, label: title(id))))
    w.toolbarStyle = .unifiedCompact
    w.title = title(id) + " · 文件管理"
    w.isReleasedWhenClosed = false
    w.center()
    library = w
    NSApp.activate(ignoringOtherApps: true)
    w.makeKeyAndOrderFront(nil)
  }
}
struct PopoverPanel: View {
  @ObservedObject var model: Model
  let height: CGFloat
  @AppStorage("drag") var drag = true
  var m: Model { model }
  var target: String {
    m.destinations.isEmpty
      ? "选择阅读器"
      : m.destinations.count == 1 ? m.destinations[0].title : "已选 \(m.destinations.count) 台"
  }
  var body: some View {
    VStack(spacing: 12) {
      HStack(spacing: 12) {
        Image(systemName: "book.closed").font(.system(size: 26))
        VStack(alignment: .leading) {
          Text("EinkSend").font(.headline)
          HStack(spacing: 5) {
            Circle().fill(m.links.isEmpty ? Color.secondary : .green).frame(width: 7, height: 7)
            Text("\(m.links.count) 台在线").font(.caption).foregroundStyle(.secondary)
          }
        }
        Spacer()
        HStack(spacing: 1) {
          Button {
            m.refresh()
          } label: {
            Image(systemName: "arrow.clockwise").frame(width: 30, height: 26).contentShape(
              Rectangle())
          }.help("刷新")
          Button {
            m.show("通用")
          } label: {
            Image(systemName: "gearshape").frame(width: 30, height: 26).contentShape(Rectangle())
          }.help("设置")
          Button {
            m.dismissPopover?()
          } label: {
            Image(systemName: "xmark").frame(width: 30, height: 26).contentShape(Rectangle())
          }.help("收起")
        }.controlBar()
      }
      ScrollView {
        VStack(spacing: 10) {
          Button {
            m.picking.toggle()
            m.management = false
          } label: {
            HStack {
              Label("发送至", systemImage: "ipad").foregroundStyle(.secondary)
              Spacer()
              Text(target).lineLimit(1).bold()
              Image(systemName: "chevron.up.chevron.down")
            }
            .padding(.horizontal, 7).frame(maxWidth: .infinity, minHeight: 32).contentShape(
              Rectangle())
          }.readerControl()
          if m.picking || m.management || m.devices.isEmpty {
            picker
          } else {
            Button {
              m.choose()
            } label: {
              VStack(spacing: 5) {
                Label("选择文件", systemImage: "plus.circle").bold()
                if drag { Text("或拖放文件到这里").font(.caption) }
              }
              .frame(maxWidth: .infinity, minHeight: 62).contentShape(Rectangle())
            }.readerControl(primary: true).dropDestination(for: URL.self) { urls, _ in
              guard drag else { return false }
              m.add(urls)
              return true
            }
            if !m.pending.isEmpty {
              Button("发送待选的 \(m.pending.count) 个文件") {
                let p = m.pending
                m.pending = []
                m.add(p)
              }
            }
            if !m.message.isEmpty { Text(m.message).font(.caption).foregroundStyle(.secondary) }
            ForEach(m.active) { j in task(j) }
            let done = m.jobs.filter { $0.state == "完成" }
            if !done.isEmpty {
              HStack {
                Button("已完成  \(done.count)  " + (m.history ? "⌃" : "⌄")) { m.history.toggle() }
                Spacer()
                Button("清空") {
                  m.jobs.removeAll { $0.state == "完成" }
                  m.save()
                }
              }.buttonStyle(.plain).foregroundStyle(.secondary)
              if m.history { ForEach(done.reversed()) { j in task(j) } }
            }
          }
        }.padding(4)
      }.scrollClipDisabled()
      Divider()
      HStack {
        Button {
          if m.destinations.count == 1 {
            m.manage(m.destinations[0].id)
          } else {
            m.management = true
            m.picking = false
          }
        } label: {
          Label("文件管理", systemImage: "folder")
        }
        Spacer()
        Button("退出 EinkSend") { NSApp.terminate(nil) }.keyboardShortcut("q")
      }.readerControl().controlSize(.regular)
    }.padding(16).frame(width: 348, height: height)
  }
  var picker: some View {
    VStack(spacing: 12) {
      if m.devices.isEmpty { Text("在阅读器开启接收，点「添加设备」配对。").padding(.vertical) }
      if m.management { Text("选择一台阅读器管理文件") }
      ForEach(m.devices) { d in
        Button {
          if m.management {
            m.manage(d.id)
          } else {
            if m.selected.contains(d.id) {
              m.selected.remove(d.id)
            } else {
              m.selected.insert(d.id)
            }
            m.save()
          }
        } label: {
          HStack {
            Image(
              systemName: m.management
                ? "folder" : m.selected.contains(d.id) ? "checkmark.square.fill" : "square"
            ).foregroundStyle(Color.accentColor)
            Text(d.title).lineLimit(1)
            Spacer()
            Text(m.links[d.id] == nil ? "离线" : "在线").foregroundStyle(
              m.links[d.id] == nil ? Color.secondary : .green)
          }.contentShape(Rectangle())
        }.buttonStyle(.plain).disabled(m.management && m.links[d.id] == nil)
      }
      if !m.devices.isEmpty {
        HStack {
          if !m.management {
            Button("全选") {
              m.selected = Set(m.devices.map { $0.id })
              m.save()
            }
          }
          Spacer()
          Button("完成") {
            m.management = false
            m.picking = false
          }
        }
      }
      Divider()
      HStack {
        Button("＋ 添加设备") { m.show() }
        Spacer()
        Button("管理设备") { m.show() }
      }.buttonStyle(.link)
    }.padding(6)
  }
  func task(_ j: Job) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      HStack {
        Text(j.name).lineLimit(1).truncationMode(.middle)
        Spacer()
        if j.state == "发送中" || j.state == "等待" {
          Button("暂停") {
            if j.state == "发送中" { m.workers[j.pin]?.cancel() }
            m.change(j.id, "暂停")
          }
        } else if j.state == "失败" || j.state == "暂停" {
          Button("继续") {
            m.change(j.id, "等待")
            m.pump()
            m.scan(true)
          }
          if j.detail.contains("同名") {
            Menu("处理") {
              Button("保留两份") { m.retryJob(j, "rename") }
              Button("旧文件移入回收站后替换") { m.retryJob(j, "replace") }.disabled(
                m.links[j.pin]?.manager != true)
            }
          }
        }
        if !["完成", "准备中", "发送中"].contains(j.state) { Button("取消") { m.cancel(j) } }
      }.controlSize(.small)
      Text(
        m.title(j.pin) + " · " + (j.state == "等待" && m.links[j.pin] == nil ? "等待上线" : j.state)
          + "  " + j.detail
      ).font(.caption).foregroundStyle(.secondary).lineLimit(3)
    }
  }
}
struct SettingsPanel: View {
  @ObservedObject var m: Model
  @AppStorage("auto") var auto = true
  @AppStorage("remember") var remember = true
  @AppStorage("notifications") var notifications = false
  @AppStorage("sound") var sound = false
  @AppStorage("retry") var retry = true
  @AppStorage("restore") var restore = true
  @AppStorage("offline") var offline = true
  @AppStorage("drag") var drag = true
  @AppStorage("finder") var finder = true
  @AppStorage("policy") var policy = "rename"
  @AppStorage("days") var days = 7
  @AppStorage("keys") var keys = 0
  let tabs = ["通用", "设备管理", "传输设置", "系统集成", "关于"]
  var body: some View {
    NavigationSplitView {
      List(
        selection: Binding<String?>(get: { m.page }, set: { if let page = $0 { m.page = page } })
      ) {
        ForEach(tabs, id: \.self) { t in
          Label(t, systemImage: icon(t)).tag(t)
        }
      }.listStyle(.sidebar).navigationSplitViewColumnWidth(min: 144, ideal: 156, max: 200)
    } detail: {
      VStack(alignment: .leading, spacing: 14) {
        Text(m.page).font(.title2.bold())
        ScrollView {
          VStack(alignment: .leading, spacing: 16) {
            switch m.page {
            case "设备管理": devices
            case "通用":
              Toggle(
                "登录时启动",
                isOn: Binding(
                  get: { m.login },
                  set: { b in
                    do {
                      if b {
                        try SMAppService.mainApp.register()
                      } else {
                        try SMAppService.mainApp.unregister()
                      }
                      m.login = SMAppService.mainApp.status == .enabled
                      if b && !m.login { m.message = "请在系统设置的登录项中允许 EinkSend" }
                    } catch { m.message = error.localizedDescription }
                  }))
              Toggle("自动连接已配对的设备", isOn: $auto)
              Toggle("记住上次勾选的设备", isOn: $remember)
              Toggle("传输成功后通知", isOn: $notifications).onChange(of: notifications) { _, v in
                if v {
                  Task {
                    notifications =
                      (try? await UNUserNotificationCenter.current().requestAuthorization(options: [
                        .alert
                      ])) ?? false
                  }
                }
              }
              Toggle("完成提示音", isOn: $sound)
            case "传输设置":
              Toggle("设备离线时保留待发送文件", isOn: $offline)
              Toggle("启动时继续未完成任务", isOn: $restore)
              Toggle("网络中断时自动重试两次", isOn: $retry)
              Picker("同名文件", selection: $policy) {
                Text("自动重命名").tag("rename")
                Text("暂停并询问").tag("ask")
                Text("旧文件移入回收站后替换").tag("replace")
              }
              Text("替换需要文件管理权限。队列在 Mac 上暂存文件副本，发送完成或取消后删除。").foregroundStyle(.secondary)
              Picker("启动时保留完成记录", selection: $days) {
                ForEach([7, 30, 90, 999999], id: \.self) { d in
                  Text(d == 999999 ? "永久" : "\(d) 天").tag(d)
                }
              }
            case "系统集成":
              Toggle("允许拖放到菜单栏和发送面板", isOn: $drag)
              Toggle("接受 Finder 服务传入的文件", isOn: $finder)
              Picker("打开菜单栏面板", selection: $keys) {
                Text("未设置").tag(0)
                Text("⌥ ⇧ E").tag(1)
                Text("⌃ ⌥ B").tag(2)
                Text("⌃ ⇧ S").tag(3)
              }.onChange(of: keys) { _, v in
                if !shortcutSet(v) {
                  keys = 0
                  m.message = "快捷键已被占用"
                }
              }
              Text("在 Finder 选中文件，右键 → 服务 → 发送至我的电纸书。可在系统设置 → 键盘 → 键盘快捷键 → 服务中设置快捷键。")
            default:
              Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 84, height: 84)
              Text("EinkSend  1.0 (302)").font(.title.bold())
              Text("局域网 HTTPS 传输 · SHA-256 文件校验\n配对凭据保存在钥匙串，队列及记录保存在本机。")
              Button("复制诊断摘要") {
                let p = NSPasteboard.general
                p.clearContents()
                p.setString(
                  "EinkSend 1.0 / " + ProcessInfo.processInfo.operatingSystemVersionString
                    + " / 在线 \(m.links.count) / 待处理 \(m.active.count)", forType: .string)
              }
            }
          }.frame(maxWidth: .infinity, alignment: .leading).padding(4)
        }
        Text(m.message).foregroundStyle(.secondary).textSelection(.enabled).lineLimit(3)
      }.padding(22)
    }.navigationSplitViewStyle(.balanced).frame(width: 720, height: 520)
  }
  func icon(_ name: String) -> String {
    switch name {
    case "通用": return "gearshape"
    case "设备管理": return "ipad.and.iphone"
    case "传输设置": return "arrow.up.arrow.down"
    case "系统集成": return "macwindow"
    default: return "info.circle"
    }
  }
  var devices: some View {
    Group {
      HStack {
        Text("附近的阅读器").bold()
        Spacer()
        Button("刷新") { m.refresh() }
      }
      ForEach(m.hosts.keys.sorted(), id: \.self) { n in
        if let addr = m.hosts[n] { Button(n + "   " + addr) { m.connect(addr) } }
      }
      HStack {
        TextField("手动输入局域网 IP", text: $m.ip)
        Button("连接") { m.connect(m.ip) }
      }
      if !m.pin.isEmpty {
        Text(m.pin).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
        HStack {
          SecureField("六位配对码", text: $m.code)
          Button("配对") { m.pair() }.disabled(m.code.count != 6)
        }
      }
      if !m.pending.isEmpty {
        Button("发送 \(m.pending.count) 个文件至勾选设备") {
          let p = m.pending
          m.pending = []
          m.add(p)
        }.disabled(m.destinations.isEmpty)
        Button("放弃待选文件") { m.pending = [] }
      }
      Divider()
      ForEach($m.devices) { $d in
        VStack(alignment: .leading, spacing: 8) {
          HStack {
            Text(d.name).bold()
            Spacer()
            Text(m.links[d.id]?.ip ?? "离线")
          }
          Text(d.client + "  ·  " + String(d.id.prefix(10)) + (m.primary == d.id ? "  ·  默认" : ""))
            .foregroundStyle(.secondary)
          if let l = m.links[d.id] {
            Text((l.modern ? (l.manager ? "文件管理" : "仅传书") : "建议更新接收端") + "  ·  /" + l.folder).font(
              .callout)
          }
          TextField("本机别名", text: $d.alias).onChange(of: d.alias) { _, _ in m.save() }
          HStack {
            Button("设为默认") {
              m.primary = d.id
              m.selected = [d.id]
              m.save()
            }
            Button("文件管理") { m.manage(d.id) }.disabled(m.links[d.id] == nil)
            Button("移除") {
              let a = NSAlert()
              a.messageText = "移除 " + d.title + " 的本机配对？"
              a.addButton(withTitle: "取消")
              a.addButton(withTitle: "移除")
              if a.runModal() == .alertSecondButtonReturn { m.forget(d.id) }
            }
          }.controlSize(.small)
        }
        Divider()
      }
    }
  }
}
