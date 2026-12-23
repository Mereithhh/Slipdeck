import ApplicationServices
import ServiceManagement
import SwiftUI

struct Preferences: View {
    @ObservedObject var model: Engine
    @LocalState var name = ""
    @LocalState var host = ""
    @LocalState var key = ""
    @LocalState var port = "54731"
    @LocalState var listen = true
    @LocalState var working = false
    @LocalState var generated = false
    @LocalState var info = ""
    var body: some View {
        VStack {
            TabView {
                basic.tabItem { Label("通用", systemImage: "switch.2") }
                privacy.tabItem { Label("隐私与存储", systemImage: "lock") }
                sync.tabItem { Label("设备同步", systemImage: "arrow.triangle.2.circlepath") }
                files.tabItem { Label("迁移与备份", systemImage: "externaldrive") }
                Recovery(model: model).tabItem { Label("补录", systemImage: "tray.and.arrow.down") }
            }
            Text(info.isEmpty ? model.notice : info).font(.callout).foregroundStyle(.secondary).lineLimit(4).frame(
                maxWidth: .infinity, alignment: .leading
            ).padding(.horizontal)
        }.padding().frame(width: 620, height: 545)
            .onChange(of: model.locked) { _, v in if v { clearPairing() } }
            .onChange(of: model.privacy) { _, v in if v { clearPairing() } }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { event in
                if let window = event.object as? NSWindow, window === model.preferences { clearPairing() }
            }
    }
    var basic: some View {
        Form {
            Section {
                Toggle("自动记录新复制的内容", isOn: $model.active).onChange(of: model.active) { _, _ in model.configure() }
                Toggle("暂停记录", isOn: $model.paused).disabled(!model.active).onChange(of: model.paused) { _, _ in
                    model.configure()
                }
                Toggle("快速采集（80 毫秒，增加唤醒次数）", isOn: $model.fast).onChange(of: model.fast) { _, _ in model.configure() }
                Picker("显示历史", selection: $model.shortcut) {
                    Text("⇧⌘V").tag(0)
                    Text("⌃⌥⌘V").tag(1)
                }.onChange(of: model.shortcut) { _, _ in model.configure() }
                Toggle("回车后直接粘贴到原应用", isOn: $model.autoPaste).onChange(of: model.autoPaste) { _, _ in model.persist()
                }
                Button("请求辅助功能权限…") {
                    info = model.requestAccessibility() ? "辅助功能已允许" : "请在系统设置中允许 Slipdeck，或使用仅复制"
                }
                Toggle(
                    "登录时启动",
                    isOn: Binding(
                        get: { model.login },
                        set: { value in
                            do {
                                if value {
                                    try SMAppService.mainApp.register()
                                } else {
                                    try SMAppService.mainApp.unregister()
                                }
                                model.login = SMAppService.mainApp.status == .enabled
                                model.updateHealth()
                                if SMAppService.mainApp.status == .requiresApproval {
                                    SMAppService.openSystemSettingsLoginItems()
                                }
                            } catch { info = "开机启动设置失败，请确认已安装到「应用程序」" }
                        }))
            }
            Section("卡片与操作") {
                Picker("密度", selection: $model.density) {
                    Text("紧凑").tag(0)
                    Text("标准").tag(1)
                    Text("宽松").tag(2)
                }.pickerStyle(.segmented).onChange(of: model.density) { _, _ in model.persist() }
                Toggle("单击直接粘贴（按住 ⌘ 或 ⇧ 多选）", isOn: $model.singleClick)
                    .onChange(of: model.singleClick) { _, _ in model.persist() }
                Text("搜索示例　今天 docker　app:Chrome　device:Studio　type:image").font(.caption)
                Text("链接默认不访问网络。在预览中主动加载网页时才会连接目标网站。").font(.caption)
            }
            Section("键盘操作") {
                Text("方向键选取，⇧ 扩选，⌘1–9 快贴，⌘C 仅复制，空格预览。Tab 切换收藏板，⌘R 改名。")
                Text("⇧⌘C 建立顺序队列，继续复制可追加。每按一次 ⌥⌘V 粘贴下一条，菜单栏可取消。备用键位以 ⌃⌥⌘C 建队。")
            }.font(.callout)
        }.formStyle(.grouped)
    }
    var privacy: some View {
        Form {
            Section("本机") {
                Toggle(
                    "隐私模式（暂停记录、同步和历史显示）", isOn: Binding(get: { model.privacy }, set: { _ in model.togglePrivate() }))
                Picker("自动清理", selection: $model.days) {
                    ForEach([1, 7, 30, 90, 365, 0], id: \.self) { d in Text(d == 0 ? "不限时长" : "\(d) 天").tag(d) }
                }.onChange(of: model.days) { _, _ in
                    model.persist()
                    model.lastClean = .distantPast
                }
                Picker("未收藏的记录上限", selection: $model.limit) {
                    ForEach([1000, 10000, 100000, 0], id: \.self) { n in Text(n == 0 ? "不限数量" : "\(n) 条").tag(n) }
                }.onChange(of: model.limit) { _, _ in
                    model.persist()
                    model.lastClean = .distantPast
                }
                Toggle("在本机识别新图片中的文字", isOn: $model.recognize).onChange(of: model.recognize) { _, _ in model.persist()
                }
            }
            Section("排除应用，输入 Bundle ID，以逗号或换行分隔") {
                TextEditor(text: $model.excluded).font(.body.monospaced()).frame(height: 55).onChange(
                    of: model.excluded
                ) { _, _ in model.persist() }
                Button("选择应用…") {
                    let p = NSOpenPanel()
                    p.allowedContentTypes = [.application]
                    if p.runModal() == .OK, let url = p.url, let id = Bundle(url: url)?.bundleIdentifier {
                        model.excluded += (model.excluded.isEmpty ? "" : "\n") + id
                    }
                }
                Text("默认跳过常见密码管理器和带保密标记的内容。可搜索的本地库和备份依赖文件权限与 FileVault，备份不会自动过期。").font(.caption)
            }
        }.formStyle(.grouped)
    }
    var sync: some View {
        Form {
            Section {
                Toggle("启用已配对设备的双向同步", isOn: Binding(get: { !model.syncPaused }, set: { _ in model.toggleSync() }))
                ForEach(model.peers, id: \.id) { p in
                    HStack {
                        Text(p.name)
                        Text(model.syncPaused || model.privacy ? "已暂停" : model.states[p.id] ?? "准备中").foregroundStyle(
                            .secondary)
                        Spacer()
                        Button("移除", role: .destructive) {
                            guard confirm("停止与这台设备同步并删除配对密钥？另一台 Mac 上已有的数据会保留。") else { return }
                            do {
                                try Keys.remove(p.id)
                                model.peers.removeAll { $0.id == p.id }
                                model.persist()
                                model.connect()
                                model.q.async {
                                    do { try Inbox.clear(model.store.url, p.id) } catch {
                                        DispatchQueue.main.async { info = "配对已移除，未能清理未完成的传输文件" }
                                    }
                                }
                                model.rebuildMenu()
                            } catch { info = "无法移除钥匙串中的配对密钥" }
                        }
                    }
                }
            }
            Section("添加设备") {
                Picker("当前 Mac", selection: $listen) {
                    Text("等待连接").tag(true)
                    Text("主动连接").tag(false)
                }.pickerStyle(.segmented)
                    .onChange(of: listen) { _, _ in
                        key = ""
                        generated = false
                    }
                TextField("另一台 Mac 的名称", text: $name)
                if !listen { TextField("对端 Tailscale 地址或局域网主机名", text: $host) }
                TextField("端口", text: $port)
                if listen {
                    Button("生成独立配对密钥") {
                        key = Keys.generate().base64EncodedString()
                        generated = true
                    }
                    if generated {
                        Text(key).font(.system(size: 11, design: .monospaced)).textSelection(.disabled)
                            .privacySensitive()
                    }
                } else {
                    SecureField("输入另一端生成的配对密钥", text: $key)
                }
                Text("只在可信网络使用。一端等待，另一端主动连接。请在另一台 Mac 上手输密钥，勿复制。启用后会同步全部历史与收藏。").font(.caption)
                Button("保存配对") { pair() }.disabled(name.isEmpty || key.isEmpty || (!listen && host.isEmpty))
            }
        }.formStyle(.grouped)
    }
    private func clearPairing() {
        key = ""
        generated = false
    }
    func pair() {
        guard let data = Data(base64Encoded: key), data.count == 32, let n = UInt16(port), n > 1023,
            !model.peers.contains(where: { $0.name == name || (listen && $0.host.isEmpty && $0.port == n) })
        else {
            info = "请检查配对密钥、设备名或端口冲突"
            return
        }
        let p = Peer(name: name, host: listen ? "" : host, port: n)
        do {
            try Keys.save(p.id, data)
            model.peers.append(p)
            model.persist()
            model.connect()
            model.rebuildMenu()
            key = ""
            name = ""
            host = ""
            generated = false
            info = "配对已保存"
        } catch { info = "无法写入钥匙串" }
    }
    var files: some View {
        Form {
            Section("从 Paste 导入") {
                Text("在本机创建临时只读副本，预览后再决定是否导入。导入前自动备份，重复导入会去重。")
                Button("预览本机 Paste（Setapp）") { preview(ImportCopy.setapp) }
                Button("选择副本并预览…") { preview() }
            }
            Section("本地备份") {
                Text("备份含原始内容，仅保存在 FileVault 或加密外置盘上。恢复前先停用记录并移除配对，恢复会替换整个本地库。")
                Button("导出完整备份…") {
                    let p = NSSavePanel()
                    p.nameFieldStringValue = "Slipdeck-\(Int(Date().timeIntervalSince1970)).slipdeck"
                    if p.runModal() == .OK, let url = p.url {
                        perform { s in
                            try s.sql.snapshot(url)
                            return "已导出并通过完整性检查"
                        }
                    }
                }
                Button("恢复备份…") {
                    let p = NSOpenPanel()
                    guard p.runModal() == .OK, let url = p.url, confirm("当前历史将先备份，再替换为所选版本。继续？") else { return }
                    perform { s in
                        try s.restore(url)
                        return "本地库已恢复"
                    }
                }.disabled(model.active || !model.peers.isEmpty)
                Button("在访达中查看数据目录") { NSWorkspace.shared.open(model.store.url.deletingLastPathComponent()) }
            }
            if working { ProgressView().controlSize(.small) }
        }.formStyle(.grouped).disabled(working)
    }
    func confirm(_ msg: String) -> Bool {
        let a = NSAlert()
        a.messageText = msg
        a.addButton(withTitle: "继续")
        a.addButton(withTitle: "取消")
        return a.runModal() == .alertFirstButtonReturn
    }
    func perform(_ operation: @escaping (Store) throws -> String) {
        working = true
        info = "处理中…"
        model.q.async {
            do {
                let result = try operation(model.store)
                DispatchQueue.main.async {
                    working = false
                    info = result
                    model.imageCache.removeAllObjects()
                    model.reloadIfOpen()
                }
            } catch {
                DispatchQueue.main.async {
                    working = false
                    info = "操作失败，请检查版本、可用空间、文件权限和目标是否已存在"
                }
            }
        }
    }
    func preview(_ local: URL? = nil) {
        guard !model.active, model.syncPaused, !model.privacy, !model.locked else {
            info = "请先关闭记录、暂停同步并退出隐私模式"
            return
        }
        let dir: URL
        if let local {
            dir = local
        } else {
            let p = NSOpenPanel()
            p.canChooseDirectories = true
            p.canChooseFiles = false
            guard p.runModal() == .OK, let chosen = p.url else { return }
            dir = chosen
        }
        let root = model.store.url.deletingLastPathComponent()
        let exclude = model.exclusions
        working = true
        info = "正在检查副本…"
        DispatchQueue.global(qos: .utility).async {
            let copy = try? ImportCopy(source: dir, under: root)
            let result = try? copy?.scan(excluded: exclude)
            DispatchQueue.main.async {
                working = false
                guard let result, let copy else {
                    info = "无法读取副本，检查数据库版本和目录"
                    return
                }
                info = result.summary
                guard !model.active, model.syncPaused, !model.privacy, !model.locked, exclude == model.exclusions,
                    confirm(result.summary + "\n只导入可读项目？")
                else { return }
                perform { s in
                    _ = try s.backup()
                    let actual = try copy.scan(into: s, excluded: exclude)
                    return actual.summary
                }
            }
        }
    }
}
