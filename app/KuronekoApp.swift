import SwiftUI
import AppKit

struct CharacterAvatarView: View {
    var name: String
    var path: String?
    var size: CGFloat = 42
    var cornerRadius: CGFloat = 10

    var body: some View {
        Group {
            if let path = path, let img = NSImage(contentsOfFile: path) {
                Image(nsImage: img).resizable().scaledToFill()
            } else {
                ZStack {
                    FabricTheme.logoGradient
                    Text(String(name.prefix(1)))
                        .font(.system(size: size * 0.42, weight: .bold))
                        .foregroundStyle(.white)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }
}

enum CharacterSheetMode: Identifiable {
    case create
    case edit(VoiceCharacter)

    var id: String {
        switch self {
        case .create: return "create"
        case .edit(let c): return "edit-\(c.id)"
        }
    }
}

struct CharacterEditorSheet: View {
    @ObservedObject var studio: StudioEngine
    var mode: CharacterSheetMode
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var note = ""
    @State private var avatar: URL?
    @State private var errorMsg = ""

    private var isCreate: Bool {
        if case .create = mode { return true }
        return false
    }

    private var editingCharacter: VoiceCharacter? {
        if case .edit(let c) = mode { return c }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(isCreate ? "新建角色" : "编辑角色")
                .font(.system(size: 18, weight: .bold))
                .foregroundStyle(FabricTheme.ink)

            HStack(spacing: 14) {
                Button { pickAvatar() } label: {
                    CharacterAvatarView(name: name.isEmpty ? "角" : name, path: avatar?.path, size: 64, cornerRadius: 12)
                        .overlay(RoundedRectangle(cornerRadius: 12).stroke(FabricTheme.border, lineWidth: 1))
                }
                .buttonStyle(.plain)

                VStack(alignment: .leading, spacing: 6) {
                    Button("选择头像图片") { pickAvatar() }
                        .buttonStyle(FabricOutlineButtonStyle())
                    if avatar != nil {
                        Button("清除头像") { avatar = nil }
                            .buttonStyle(.plain)
                            .font(.system(size: 11.5))
                            .foregroundStyle(FabricTheme.muted)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("角色名称").font(.system(size: 12, weight: .medium)).foregroundStyle(FabricTheme.ink)
                TextField("例如：天馬咲希", text: $name)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .padding(9)
                    .background(Color.white)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(FabricTheme.border, lineWidth: 1))
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("备注（可选）").font(.system(size: 12, weight: .medium)).foregroundStyle(FabricTheme.ink)
                TextField("比如声线风格、作品来源等", text: $note)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5))
                    .padding(9)
                    .background(Color.white)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(FabricTheme.border, lineWidth: 1))
            }

            if !errorMsg.isEmpty {
                Text(errorMsg).font(.system(size: 11.5)).foregroundStyle(FabricTheme.danger)
            }

            HStack {
                Button("取消") { dismiss() }
                    .buttonStyle(FabricOutlineButtonStyle())
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button(isCreate ? "创建角色" : "保存修改") {
                    if studio.saveCharacter(name: name, note: note, avatar: avatar, create: isCreate, editingId: editingCharacter?.id) {
                        dismiss()
                    } else {
                        errorMsg = studio.error
                    }
                }
                .buttonStyle(FabricPrimaryButtonStyle(enabled: !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
                .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 400)
        .background(FabricTheme.windowBg)
        .onAppear {
            if let c = editingCharacter {
                name = c.name
                note = c.note
                avatar = c.avatar.map { URL(fileURLWithPath: $0) }
            }
        }
    }

    private func pickAvatar() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            if NSImage(contentsOf: url) != nil {
                avatar = url
                errorMsg = ""
            } else {
                errorMsg = "无法读取这张图片。"
            }
        }
    }
}

/// Fabric-style Models & Characters Management Page
struct ModelsAndCharactersView: View {
    @ObservedObject var studio: StudioEngine
    @State private var editorMode: CharacterSheetMode?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("模型与角色")
                    .font(.system(size: 22, weight: .bold))
                    .foregroundStyle(FabricTheme.ink)
                Spacer()
                Button("重新扫描模型") {
                    Task { await studio.refreshModels() }
                }
                .buttonStyle(FabricOutlineButtonStyle())
                .disabled(!studio.ready || studio.busy)

                Button("新建角色") {
                    editorMode = .create
                }
                .buttonStyle(FabricPrimaryButtonStyle(enabled: !studio.busy))
                .disabled(studio.busy)
            }

            // Local 3-Model Status Row (v2 Pro first, clean without descriptions)
            HStack(spacing: 12) {
                ForEach(ModelVariant.allCases) { m in
                    let isReady = studio.inventory.variants[m.rawValue]?.ready ?? true
                    let weightsCount = (studio.inventory.weights[m.rawValue]?.sovits.count ?? 0)
                    FabricCard(padding: 14, radius: 12) {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Text(m.displayName)
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(FabricTheme.ink)
                                Spacer()
                                SoftTag(text: isReady ? "已就绪" : "缺少文件", color: isReady ? FabricTheme.success : FabricTheme.danger)
                            }
                            HStack {
                                Text("已扫描角色权重：\(weightsCount) 个")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(FabricTheme.muted)
                                Spacer()
                                Button(studio.variant == m.rawValue ? "当前使用中" : "切换使用") {
                                    withAnimation(FabricTheme.tabSpring) {
                                        studio.variant = m.rawValue
                                    }
                                }
                                .buttonStyle(FabricOutlineButtonStyle())
                                .disabled(studio.variant == m.rawValue || studio.busy)
                            }
                        }
                    }
                }
            }

            // Character Library Grid
            HStack {
                Text("角色库（\(studio.library.characters.count) 个）")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(FabricTheme.ink)
                Spacer()
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").font(.system(size: 11)).foregroundStyle(FabricTheme.subtle)
                    TextField("搜索角色", text: $studio.searchQuery)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .frame(width: 200)
                .background(Color.white)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(FabricTheme.border, lineWidth: 1))
            }

            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 280), spacing: 12)], spacing: 12) {
                    ForEach(studio.filteredCharacters) { character in
                        let selected = studio.library.selected == character.id
                        FabricCard(padding: 14, radius: 12) {
                            VStack(alignment: .leading, spacing: 10) {
                                HStack(spacing: 12) {
                                    CharacterAvatarView(name: character.name, path: character.avatar, size: 48, cornerRadius: 10)
                                    VStack(alignment: .leading, spacing: 3) {
                                        HStack {
                                            Text(character.name)
                                                .font(.system(size: 14, weight: .semibold))
                                                .foregroundStyle(FabricTheme.ink)
                                            if selected {
                                                SoftTag(text: "当前角色", color: FabricTheme.blue)
                                            }
                                        }
                                        let cleanNote = character.note.localizedCaseInsensitiveContains("codex") ? "" : character.note
                                        Text(cleanNote.isEmpty ? "默认模型：\(character.settings.variant) · \(character.records.count) 条记录" : cleanNote)
                                            .font(.system(size: 11.5))
                                            .foregroundStyle(FabricTheme.muted)
                                            .lineLimit(1)
                                    }
                                    Spacer()
                                }

                                HStack(spacing: 6) {
                                    Button("去合成") {
                                        studio.selectCharacter(character.id)
                                        studio.activeTab = .synthesis
                                    }
                                    .buttonStyle(FabricPrimaryButtonStyle(enabled: !studio.busy))

                                    Button("训练") {
                                        studio.selectCharacter(character.id)
                                        studio.activeTab = .training
                                    }
                                    .buttonStyle(FabricOutlineButtonStyle())

                                    Button("编辑") {
                                        studio.selectCharacter(character.id)
                                        editorMode = .edit(character)
                                    }
                                    .buttonStyle(FabricOutlineButtonStyle())

                                    Spacer()

                                    Button {
                                        studio.deleteCharacter(character.id)
                                    } label: {
                                        Image(systemName: "trash").font(.system(size: 12)).foregroundStyle(FabricTheme.danger)
                                    }
                                    .buttonStyle(.plain)
                                    .help("删除角色")
                                }
                            }
                        }
                        .overlay(
                            RoundedRectangle(cornerRadius: 12)
                                .stroke(selected ? FabricTheme.blue : Color.clear, lineWidth: 1.5)
                        )
                    }
                }
            }
        }
        .sheet(item: $editorMode) { mode in
            CharacterEditorSheet(studio: studio, mode: mode)
        }
    }
}

/// Plain-language Settings & Quick Tools Page
struct SettingsView: View {
    @ObservedObject var studio: StudioEngine

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("设置")
                .font(.system(size: 22, weight: .bold))
                .foregroundStyle(FabricTheme.ink)

            FabricCard(padding: 18, radius: 12) {
                VStack(alignment: .leading, spacing: 12) {
                    Text("本地运行状态")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(FabricTheme.ink)
                    HStack(spacing: 12) {
                        SoftTag(text: studio.ready ? "本地服务运行正常" : "正在启动...", color: studio.ready ? FabricTheme.success : FabricTheme.warning)
                        SoftTag(text: "全部数据保存在本机", color: FabricTheme.blue)
                        if studio.inventory.asrReady {
                            SoftTag(text: "本地中文识别已就绪", color: FabricTheme.indigo)
                        }
                    }
                    HStack {
                        Text("GPT-SoVITS 核心目录：\(studio.gsvRootPath)")
                            .font(.system(size: 11.5))
                            .foregroundStyle(FabricTheme.muted)
                            .lineLimit(1)
                        Spacer()
                        Button("选择目录") {
                            studio.chooseGsvRootFolder()
                        }
                        .buttonStyle(FabricOutlineButtonStyle())
                        Button("重启本地服务") {
                            studio.restartBackend()
                        }
                        .buttonStyle(FabricOutlineButtonStyle())
                    }
                    Text("应用数据目录：\(AppPaths.dataRoot.path)")
                        .font(.system(size: 11.5))
                        .foregroundStyle(FabricTheme.muted)
                        .lineLimit(1)
                }
            }

            FabricCard(padding: 18, radius: 12) {
                VStack(alignment: .leading, spacing: 12) {
                    Text("快捷文件夹与工具")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(FabricTheme.ink)
                    HStack(spacing: 10) {
                        Button("打开生成的音频文件夹") {
                            NSWorkspace.shared.open(AppPaths.dataRoot.appendingPathComponent("outputs"))
                        }
                        .buttonStyle(FabricOutlineButtonStyle())

                        Button("打开角色库文件夹") {
                            NSWorkspace.shared.open(AppPaths.dataRoot.appendingPathComponent("characters"))
                        }
                        .buttonStyle(FabricOutlineButtonStyle())

                        Button("打开运行日志") {
                            NSWorkspace.shared.open(AppPaths.dataRoot.appendingPathComponent("logs/studio.log"))
                        }
                        .buttonStyle(FabricOutlineButtonStyle())

                        Button("打开 GPT-SoVITS 目录") {
                            NSWorkspace.shared.open(AppPaths.gsvRoot)
                        }
                        .buttonStyle(FabricOutlineButtonStyle())
                    }
                }
            }

            Spacer()
        }
    }
}

struct MainContentView: View {
    @ObservedObject var studio: StudioEngine
    @Namespace private var navPillNS

    var body: some View {
        VStack(spacing: 0) {
            // Fabric-style Top Navigation Bar
            topNavBar

            Divider().overlay(FabricTheme.border)

            if studio.needsEnvironmentSetup {
                HStack(spacing: 12) {
                    Image(systemName: "wrench.and.screwdriver.fill")
                        .foregroundStyle(FabricTheme.warning)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("尚未检测到 GPT-SoVITS 本地运行环境")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(FabricTheme.ink)
                        Text("如果你已安装 GPT-SoVITS，请点击右侧选择目录；首次使用请先在终端运行项目根目录的 ./setup.sh 一键配置。")
                            .font(.system(size: 11.5))
                            .foregroundStyle(FabricTheme.muted)
                    }
                    Spacer()
                    Button("选择 GPT-SoVITS 目录") {
                        studio.chooseGsvRootFolder()
                    }
                    .buttonStyle(FabricPrimaryButtonStyle(enabled: true))
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 12)
                .background(FabricTheme.warning.opacity(0.10))
                Divider().overlay(FabricTheme.border)
            }

            // Main Page Content with smooth transition
            Group {
                switch studio.activeTab {
                case .synthesis:
                    SynthesisView(studio: studio)
                case .models:
                    ModelsAndCharactersView(studio: studio)
                case .training:
                    TrainingStudioView(studio: studio)
                case .settings:
                    SettingsView(studio: studio)
                }
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 18)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .animation(.easeInOut(duration: 0.16), value: studio.activeTab)
        }
        .background(FabricTheme.windowBg)
        .foregroundStyle(FabricTheme.ink)
        .preferredColorScheme(.light)
        .frame(minWidth: 1120, minHeight: 740)
        .task { await studio.start() }
    }

    private var topNavBar: some View {
        ZStack {
            // Centered Floating Pill Navigation with smooth sliding capsule
            HStack(spacing: 4) {
                ForEach(WorkspaceTab.allCases, id: \.self) { tab in
                    SlidingPillButton(
                        title: tab.rawValue,
                        active: studio.activeTab == tab,
                        namespace: navPillNS
                    ) {
                        withAnimation(FabricTheme.tabSpring) {
                            studio.activeTab = tab
                        }
                    }
                }
            }
            .padding(3)
            .background(FabricTheme.pillBg)
            .clipShape(Capsule())

            // Left Logo (comfortably inset at top-left) + Right Status Dot
            HStack {
                HStack(spacing: 8) {
                    KanasoraLogoMark(size: 21)
                    Text("GPT-SoVITS カナソラ")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(FabricTheme.ink)
                }
                .padding(.leading, 22)

                Spacer()

                HStack(spacing: 6) {
                    Circle()
                        .fill(studio.ready ? FabricTheme.success : FabricTheme.warning)
                        .frame(width: 7, height: 7)
                    Text(studio.ready ? "本地已连接" : "启动中")
                        .font(.system(size: 11.5))
                        .foregroundStyle(FabricTheme.muted)
                }
                .padding(.trailing, 22)
            }
        }
        .padding(.top, 26)
        .padding(.bottom, 10)
        .background(Color.white.opacity(0.94))
    }
}

final class KanasoraAppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated { StudioEngine.shared.shutdown() }
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.activate(ignoringOtherApps: true)
    }
}

@main
struct GPTSoVITSKanasoraApp: App {
    @NSApplicationDelegateAdaptor(KanasoraAppDelegate.self) var delegate
    @StateObject private var studio = StudioEngine.shared

    var body: some Scene {
        Window("GPT-SoVITS カナソラ", id: "kanasora-studio") {
            MainContentView(studio: studio)
        }
        .defaultSize(width: 1200, height: 780)
        .windowStyle(.hiddenTitleBar)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandGroup(replacing: .help) {
                Button("打开运行日志") {
                    NSWorkspace.shared.open(AppPaths.dataRoot.appendingPathComponent("logs/studio.log"))
                }
                Button("打开生成的音频文件夹") {
                    NSWorkspace.shared.open(AppPaths.dataRoot.appendingPathComponent("outputs"))
                }
                Button("打开角色库文件夹") {
                    NSWorkspace.shared.open(AppPaths.dataRoot.appendingPathComponent("characters"))
                }
                Divider()
                Button("选择 GPT-SoVITS 目录…") {
                    StudioEngine.shared.chooseGsvRootFolder()
                }
            }
        }
    }
}
