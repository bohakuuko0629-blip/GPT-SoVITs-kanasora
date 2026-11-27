import SwiftUI
import AppKit

/// Fabric-inspired clean 3-column synthesis workspace:
/// Top: Title + Character Banner
/// Bottom: Left (参考音频) | Center (文本与合成) | Right (合成记录)
struct SynthesisView: View {
    @ObservedObject var studio: StudioEngine

    @State private var refSearch = ""
    @State private var showMoreSettings = false
    @State private var dropTargeted = false
    @State private var selectedRecordId: String?
    @State private var showingSavePreset = false
    @State private var presetLabel = ""
    @Namespace private var modelPillNS

    private var activeRecord: VoiceRecord? {
        if let id = selectedRecordId, let found = studio.selectedCharacter.records.first(where: { $0.id == id }) {
            return found
        }
        return studio.selectedCharacter.records.first
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Page Title Row (matches Fabric "合成" header)
            HStack(alignment: .center) {
                Text("合成")
                    .font(.system(size: 22, weight: .bold))
                    .foregroundStyle(FabricTheme.ink)
                Spacer()
                // Clean 3-Model Sliding Pill (v2 Pro first, no extra descriptions)
                HStack(spacing: 3) {
                    ForEach(ModelVariant.allCases) { model in
                        SlidingPillButton(
                            title: model.displayName,
                            active: studio.variant == model.rawValue,
                            namespace: modelPillNS
                        ) {
                            withAnimation(FabricTheme.tabSpring) {
                                studio.variant = model.rawValue
                            }
                        }
                        .disabled(studio.busy)
                    }
                }
                .padding(3)
                .background(FabricTheme.pillBg)
                .clipShape(Capsule())
            }

            // Full-Width Character Banner Card (matches Fabric's つくよみちゃん banner)
            characterBanner

            // 3-Column Main Area
            HStack(alignment: .top, spacing: 16) {
                referenceAudioColumn
                    .frame(width: 276)
                centerTextColumn
                    .frame(maxWidth: .infinity)
                historyRecordsColumn
                    .frame(width: 292)
            }
            .frame(maxHeight: .infinity)
        }
        .onChange(of: studio.selectedCharacter.records.first?.id) { _, newId in
            if let id = newId { selectedRecordId = id }
        }
    }

    // MARK: - Character Banner

    private var characterBanner: some View {
        FabricCard(padding: 14, radius: 12) {
            HStack(spacing: 14) {
                CharacterAvatarView(name: studio.selectedCharacter.name, path: studio.selectedCharacter.avatar, size: 46, cornerRadius: 10)

                VStack(alignment: .leading, spacing: 3) {
                    Text(studio.selectedCharacter.name)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(FabricTheme.ink)
                    HStack(spacing: 6) {
                        Text("模型：\(studio.currentVariantEnum.displayName)")
                        if let sov = studio.selectedSovitsWeights[studio.variant], !sov.isEmpty {
                            Text("· \(URL(fileURLWithPath: sov).lastPathComponent)")
                                .lineLimit(1)
                        }
                    }
                    .font(.system(size: 11.5))
                    .foregroundStyle(FabricTheme.muted)
                }

                Spacer()

                // Character Quick Switcher Dropdown
                Menu {
                    Button("临时工作台") { studio.selectCharacter("draft") }
                    if !studio.library.characters.isEmpty { Divider() }
                    ForEach(studio.library.characters) { c in
                        Button(c.name) { studio.selectCharacter(c.id) }
                    }
                } label: {
                    HStack {
                        Text(studio.selectedCharacter.name)
                            .font(.system(size: 12.5))
                            .foregroundStyle(FabricTheme.ink)
                            .lineLimit(1)
                        Spacer()
                        Image(systemName: "chevron.down")
                            .font(.system(size: 10))
                            .foregroundStyle(FabricTheme.muted)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .frame(width: 170)
                    .background(Color.white)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(FabricTheme.border, lineWidth: 1))
                }
                .menuStyle(.borderlessButton)
                .disabled(studio.busy)

                Button("重新扫描") {
                    Task { await studio.refreshModels() }
                }
                .buttonStyle(FabricOutlineButtonStyle())
                .disabled(studio.busy)

                Button("在模型页管理") {
                    studio.activeTab = .models
                }
                .buttonStyle(FabricOutlineButtonStyle())
            }
        }
    }

    // MARK: - Left Column: 参考音频（支持最多 7 条独立参考声音）

    private var referenceAudioColumn: some View {
        let filteredRefs = studio.currentReferences.filter {
            refSearch.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || $0.label.localizedCaseInsensitiveContains(refSearch)
                || $0.prompt.localizedCaseInsensitiveContains(refSearch)
        }

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Text("参考音频")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(FabricTheme.ink)
                Text("\(studio.currentReferences.count)/7 条")
                    .font(.system(size: 11.5))
                    .foregroundStyle(FabricTheme.muted)
                Spacer()
            }

            HStack(spacing: 6) {
                Button("上传参考音频") { studio.selectReference() }
                    .buttonStyle(FabricOutlineButtonStyle())
                    .disabled(studio.busy || studio.recognizingReference || studio.currentReferences.count >= 7)

                if studio.inventory.asrReady {
                    Button(studio.recognizingReference ? "识别中..." : "自动语音识别") {
                        Task { await studio.recognizeReferenceAudio() }
                    }
                    .buttonStyle(FabricOutlineButtonStyle())
                    .disabled(!studio.ready || studio.busy || studio.recognizingReference || studio.currentReferences.isEmpty)
                }
                Spacer()
            }

            // Search bar
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11))
                    .foregroundStyle(FabricTheme.subtle)
                TextField("搜索", text: $refSearch)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Color.white)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(FabricTheme.border, lineWidth: 1))

            // Multi-Reference List + Independent Prompt Editor
            FabricCard(padding: 8, radius: 12) {
                VStack(spacing: 8) {
                    if studio.currentReferences.isEmpty {
                        Button { studio.selectReference() } label: {
                            VStack(spacing: 6) {
                                Image(systemName: "waveform.badge.plus")
                                    .font(.system(size: 22))
                                    .foregroundStyle(FabricTheme.blue)
                                Text("点击或拖入上传参考音频")
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(FabricTheme.ink)
                                Text("最多 7 条 · 每条 3 到 10 秒清晰单人声")
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(FabricTheme.muted)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 26)
                            .background(dropTargeted ? FabricTheme.selectedRowBg : FabricTheme.fieldBg)
                            .clipShape(RoundedRectangle(cornerRadius: 9))
                            .contentShape(RoundedRectangle(cornerRadius: 9))
                        }
                        .buttonStyle(.plain)
                        .disabled(studio.busy)
                        Spacer(minLength: 0)
                    } else {
                        ScrollView {
                            LazyVStack(spacing: 5) {
                                ForEach(filteredRefs) { item in
                                    let isSelected = studio.activeReferenceId == item.id
                                    let itemURL = URL(fileURLWithPath: item.audioPath)
                                    let isValid = item.duration >= 3 && item.duration <= 10
                                    HStack(spacing: 9) {
                                        Button { studio.togglePlayback(itemURL) } label: {
                                            Image(systemName: studio.playing == itemURL ? "pause.circle.fill" : "play.circle.fill")
                                                .font(.system(size: 20))
                                                .foregroundStyle(isSelected ? FabricTheme.warning : FabricTheme.subtle)
                                        }
                                        .buttonStyle(.plain)

                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(itemURL.lastPathComponent)
                                                .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
                                                .foregroundStyle(isSelected ? FabricTheme.warning : FabricTheme.ink)
                                                .lineLimit(1)
                                            Text("\(item.language)，时长 \(String(format: "%.1f", item.duration)) 秒" + (isValid ? "" : "（建议 3–10 秒）"))
                                                .font(.system(size: 10.5, weight: isSelected ? .medium : .regular))
                                                .foregroundStyle(isSelected ? FabricTheme.warning : FabricTheme.muted)
                                        }

                                        Spacer()

                                        Button {
                                            studio.removeReferencePreset(item.id)
                                        } label: {
                                            Image(systemName: "xmark")
                                                .font(.system(size: 10, weight: .medium))
                                                .foregroundStyle(isSelected ? FabricTheme.warning.opacity(0.8) : FabricTheme.subtle)
                                                .frame(width: 22, height: 22)
                                                .contentShape(Circle())
                                        }
                                        .buttonStyle(.plain)
                                        .help("移除此参考音频")
                                    }
                                    .padding(9)
                                    .background(isSelected ? FabricTheme.warning.opacity(0.12) : Color.clear)
                                    .clipShape(RoundedRectangle(cornerRadius: 8))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 8)
                                            .stroke(isSelected ? FabricTheme.warning.opacity(0.5) : Color.clear, lineWidth: 1)
                                    )
                                    .contentShape(RoundedRectangle(cornerRadius: 8))
                                    .onTapGesture {
                                        withAnimation(.easeOut(duration: 0.14)) {
                                            studio.applyReferencePreset(item)
                                        }
                                    }
                                }
                            }
                        }
                        .frame(maxHeight: .infinity)
                    }

                    Divider().overlay(FabricTheme.border)

                    // Independent Reference Prompt Editor for currently selected item
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("参考音频文字")
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(FabricTheme.muted)
                            Spacer()
                            languageDropdown(selection: $studio.referenceLanguage)
                        }
                        ZStack(alignment: .topLeading) {
                            if studio.prompt.isEmpty {
                                Text(studio.activeReferenceId == nil ? "上传参考音频后填写或自动识别..." : "填写当前选中音频说的话，或点上方「自动语音识别」...")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(FabricTheme.subtle)
                                    .padding(.top, 8)
                                    .padding(.leading, 8)
                                    .allowsHitTesting(false)
                            }
                            TextEditor(text: $studio.prompt)
                                .font(.system(size: 12))
                                .scrollContentBackground(.hidden)
                                .padding(6)
                                .frame(height: 76)
                                .background(FabricTheme.fieldBg)
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                                .overlay(RoundedRectangle(cornerRadius: 8).stroke(FabricTheme.border, lineWidth: 1))
                                .disabled(studio.busy || studio.activeReferenceId == nil)
                        }
                    }
                    .padding(4)
                }
            }
            .onDrop(of: [.fileURL], isTargeted: $dropTargeted) { providers in
                guard !studio.busy else { return false }
                var collected: [URL] = []
                let group = DispatchGroup()
                for p in providers {
                    group.enter()
                    _ = p.loadObject(ofClass: URL.self) { url, _ in
                        if let u = url { collected.append(u) }
                        group.leave()
                    }
                }
                group.notify(queue: .main) {
                    if !collected.isEmpty {
                        Task { @MainActor in await studio.addReferenceAudios(collected) }
                    }
                }
                return true
            }
        }
    }

    // MARK: - Center Column: 文本与合成

    private var centerTextColumn: some View {
        let varWeights = studio.inventory.weights[studio.variant] ?? VariantWeights()
        let sovitsBinding = Binding<String>(
            get: { studio.selectedSovitsWeights[studio.variant] ?? "" },
            set: { studio.selectedSovitsWeights[studio.variant] = $0 }
        )
        let gptBinding = Binding<String>(
            get: { studio.selectedGptWeights[studio.variant] ?? "" },
            set: { studio.selectedGptWeights[studio.variant] = $0 }
        )

        return VStack(alignment: .leading, spacing: 10) {
            Text("文本")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(FabricTheme.ink)

            FabricCard(padding: 16, radius: 12) {
                VStack(alignment: .leading, spacing: 14) {
                    // Main Text Editor
                    ZStack(alignment: .topLeading) {
                        if studio.text.isEmpty {
                            Text("输入要合成的文本...")
                                .font(.system(size: 13.5))
                                .foregroundStyle(FabricTheme.subtle)
                                .padding(.top, 8)
                                .padding(.leading, 6)
                                .allowsHitTesting(false)
                        }
                        TextEditor(text: $studio.text)
                            .font(.system(size: 14))
                            .lineSpacing(5)
                            .scrollContentBackground(.hidden)
                            .frame(minHeight: 160, maxHeight: .infinity)
                            .disabled(studio.busy)
                    }

                    Divider().overlay(FabricTheme.border)

                    // Language & Split Method Row (just like Fabric!)
                    HStack(spacing: 14) {
                        HStack(spacing: 8) {
                            Text("文本语言")
                                .font(.system(size: 12))
                                .foregroundStyle(FabricTheme.muted)
                            Picker("文本语言", selection: $studio.textLanguage) {
                                ForEach(kSupportedLanguages, id: \.self) { Text($0).tag($0) }
                            }
                            .labelsHidden()
                            .frame(width: 124)
                        }

                        HStack(spacing: 8) {
                            Text("切分方式")
                                .font(.system(size: 12))
                                .foregroundStyle(FabricTheme.muted)
                            Picker("切分方式", selection: $studio.textSplitMethod) {
                                ForEach(kCutMethods, id: \.self) { Text($0).tag($0) }
                            }
                            .labelsHidden()
                            .frame(width: 124)
                        }
                        Spacer()
                    }
                    .disabled(studio.busy)

                    // Weight Selection Row (simple & direct)
                    HStack(spacing: 12) {
                        Text("声音权重")
                            .font(.system(size: 12))
                            .foregroundStyle(FabricTheme.muted)

                        Picker("声音权重", selection: sovitsBinding) {
                            Text("默认基础声音 (\(studio.currentVariantEnum.displayName))").tag("")
                            if let own = studio.training.sovitsModels[studio.variant] {
                                Text("本角色已训练：\(URL(fileURLWithPath: own).lastPathComponent)").tag(own)
                            }
                            ForEach(varWeights.sovits) { w in
                                Text(w.name).tag(w.path)
                            }
                        }
                        .labelsHidden()
                        .frame(maxWidth: 230)

                        if studio.variant == "v2Pro" || !varWeights.gpt.isEmpty {
                            Picker("语音节奏", selection: gptBinding) {
                                Text("默认节奏 (s1v3)").tag("")
                                if let ownGpt = studio.training.gptModels[studio.variant] {
                                    Text("本角色已训练：\(URL(fileURLWithPath: ownGpt).lastPathComponent)").tag(ownGpt)
                                }
                                ForEach(varWeights.gpt) { w in
                                    Text(w.name).tag(w.path)
                                }
                            }
                            .labelsHidden()
                            .frame(maxWidth: 210)
                        }
                        Spacer()
                    }
                    .disabled(studio.busy)

                    // Action Row: 字数 + 防漏字 + 更多设置 + 开始合成 (exact Fabric row!)
                    HStack(spacing: 12) {
                        Text("\(studio.text.count) 字")
                            .font(.system(size: 12))
                            .foregroundStyle(FabricTheme.muted)

                        Toggle("防漏字", isOn: $studio.antiOmission)
                            .toggleStyle(.checkbox)
                            .font(.system(size: 12))
                            .foregroundStyle(FabricTheme.ink)
                            .help("自动分句并检查是否漏字，发现漏字会自动重试")
                            .disabled(studio.busy)

                        Button {
                            withAnimation(.easeInOut(duration: 0.15)) { showMoreSettings.toggle() }
                        } label: {
                            HStack(spacing: 3) {
                                Text("语速与高级")
                                Image(systemName: showMoreSettings ? "chevron.up" : "chevron.down")
                                    .font(.system(size: 9))
                            }
                            .font(.system(size: 12))
                            .foregroundStyle(FabricTheme.muted)
                        }
                        .buttonStyle(.plain)

                        Spacer()

                        if studio.busy {
                            Button("停止") { Task { await studio.cancel() } }
                                .buttonStyle(FabricOutlineButtonStyle())
                        }

                        Button(studio.busy ? "合成中..." : "开始合成") {
                            Task { await studio.generate() }
                        }
                        .buttonStyle(FabricPrimaryButtonStyle(enabled: studio.canGenerate))
                        .disabled(!studio.canGenerate)
                        .keyboardShortcut(.return, modifiers: [.command])
                    }

                    if showMoreSettings {
                        VStack(spacing: 8) {
                            HStack(spacing: 16) {
                                HStack(spacing: 6) {
                                    Text("语速").font(.system(size: 11.5)).foregroundStyle(FabricTheme.muted)
                                    Slider(value: $studio.speed, in: 0.5...2.0, step: 0.05).tint(FabricTheme.blue)
                                    Text(String(format: "%.2fx", studio.speed)).font(.system(size: 11.5, design: .monospaced)).frame(width: 40)
                                }
                                Toggle("固定随机种子", isOn: $studio.useFixedSeed)
                                    .toggleStyle(.checkbox)
                                    .font(.system(size: 11.5))
                                if studio.useFixedSeed {
                                    TextField("种子", value: $studio.seed, format: .number)
                                        .textFieldStyle(.roundedBorder)
                                        .frame(width: 66)
                                        .font(.system(size: 11.5))
                                }
                            }
                            HStack(spacing: 16) {
                                HStack(spacing: 6) {
                                    Text("自然度").font(.system(size: 11.5)).foregroundStyle(FabricTheme.muted)
                                    Slider(value: $studio.temperature, in: 0.2...1.5, step: 0.05).tint(FabricTheme.blue)
                                    Text(String(format: "%.2f", studio.temperature)).font(.system(size: 11.5, design: .monospaced)).frame(width: 34)
                                }
                                if studio.variant != "v2Pro" {
                                    Stepper("精细步数：\(studio.sampleSteps)", value: $studio.sampleSteps, in: (studio.variant == "v5turbo" ? 2...16 : 8...64), step: 2)
                                        .font(.system(size: 11.5))
                                }
                            }
                        }
                        .padding(10)
                        .background(FabricTheme.fieldBg)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        .disabled(studio.busy)
                    }

                    // Fabric-style sleek blue progress bar & plain status line
                    VStack(alignment: .leading, spacing: 6) {
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule().fill(FabricTheme.pillBg)
                                Capsule()
                                    .fill(FabricTheme.blue)
                                    .frame(width: studio.busy ? geo.size.width * 0.65 : (studio.result != nil ? geo.size.width : 0))
                                    .animation(.easeInOut(duration: 0.25), value: studio.busy)
                            }
                        }
                        .frame(height: 5)

                        HStack {
                            Text(statusSummaryText)
                                .font(.system(size: 11.5))
                                .foregroundStyle(studio.error.isEmpty ? FabricTheme.muted : FabricTheme.danger)
                                .lineLimit(2)
                            Spacer()
                        }
                    }
                }
            }
        }
    }

    private var statusSummaryText: String {
        if !studio.error.isEmpty { return studio.error }
        if studio.busy { return "\(studio.stage)（已用时 \(studio.elapsed) 秒）" }
        if let r = studio.result {
            let dur = String(format: "%.1f", r.duration ?? 0)
            let el = String(format: "%.1f", r.elapsed ?? 0)
            let retryNote = (r.retriesUsed ?? 0) > 0 ? "，自动补救漏字 \(r.retriesUsed!) 次" : ""
            return "已生成语音，时长 \(dur) 秒，用时 \(el) 秒\(retryNote)。"
        }
        return studio.ready ? "准备就绪，输入文字后点击「开始合成」。" : "正在启动本地语音服务，请稍候..."
    }

    // MARK: - Right Column: 合成记录

    private var historyRecordsColumn: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("合成记录")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(FabricTheme.ink)
                Text("\(studio.selectedCharacter.records.count)")
                    .font(.system(size: 11.5))
                    .foregroundStyle(FabricTheme.muted)
                Spacer()
                Text("wav")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(FabricTheme.ink)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Color.white)
                    .clipShape(RoundedRectangle(cornerRadius: 7))
                    .overlay(RoundedRectangle(cornerRadius: 7).stroke(FabricTheme.border, lineWidth: 1))
            }

            FabricCard(padding: 8, radius: 12) {
                VStack(alignment: .leading, spacing: 10) {
                    if studio.selectedCharacter.records.isEmpty {
                        VStack(spacing: 8) {
                            Image(systemName: "waveform")
                                .font(.system(size: 22))
                                .foregroundStyle(FabricTheme.subtle)
                            Text("还没有合成记录")
                                .font(.system(size: 12.5, weight: .medium))
                                .foregroundStyle(FabricTheme.muted)
                            Text("生成的语音会自动保存在这里，方便随时回听。")
                                .font(.system(size: 11))
                                .foregroundStyle(FabricTheme.subtle)
                                .multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .padding(16)
                    } else {
                        ScrollView {
                            LazyVStack(spacing: 4) {
                                ForEach(studio.selectedCharacter.records) { rec in
                                    let selected = activeRecord?.id == rec.id
                                    let audioURL = rec.audio.path.map { URL(fileURLWithPath: $0) }
                                    HStack(spacing: 9) {
                                        if let url = audioURL, FileManager.default.fileExists(atPath: url.path) {
                                            Button { studio.togglePlayback(url) } label: {
                                                Image(systemName: studio.playing == url ? "pause.circle.fill" : "play.circle.fill")
                                                    .font(.system(size: 20))
                                                    .foregroundStyle(selected ? FabricTheme.blue : FabricTheme.subtle)
                                            }
                                            .buttonStyle(.plain)
                                        }
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(rec.settings.text)
                                                .font(.system(size: 12, weight: selected ? .medium : .regular))
                                                .foregroundStyle(FabricTheme.ink)
                                                .lineLimit(1)
                                            Text("\(rec.created.formatted(date: .omitted, time: .shortened)) 合成，时长 \(String(format: "%.1f", rec.audio.duration ?? 0)) 秒")
                                                .font(.system(size: 10.5))
                                                .foregroundStyle(FabricTheme.muted)
                                        }
                                        Spacer()
                                    }
                                    .padding(9)
                                    .background(selected ? FabricTheme.selectedRowBg : Color.clear)
                                    .clipShape(RoundedRectangle(cornerRadius: 8))
                                    .contentShape(Rectangle())
                                    .onTapGesture { selectedRecordId = rec.id }
                                }
                            }
                        }
                        .frame(maxHeight: .infinity)

                        if let rec = activeRecord {
                            Divider().overlay(FabricTheme.border)
                            VStack(alignment: .leading, spacing: 6) {
                                infoRow("角色", studio.selectedCharacter.name)
                                infoRow("模型", rec.settings.variant)
                                if let p = rec.audio.path {
                                    infoRow("文件名", URL(fileURLWithPath: p).lastPathComponent)
                                }

                                // Simple listening rating
                                HStack(spacing: 6) {
                                    Text("听感")
                                        .font(.system(size: 11))
                                        .foregroundStyle(FabricTheme.muted)
                                        .frame(width: 44, alignment: .leading)
                                    ForEach(ListeningRating.allCases, id: \.self) { r in
                                        Button {
                                            withAnimation(.easeOut(duration: 0.15)) {
                                                studio.updateRecordRating(recordId: rec.id, rating: r)
                                            }
                                        } label: {
                                            Text(r.friendlyLabel)
                                                .font(.system(size: 10.5, weight: .medium))
                                                .foregroundStyle(rec.rating == r ? .white : FabricTheme.muted)
                                                .padding(.horizontal, 10)
                                                .padding(.vertical, 5)
                                                .background(rec.rating == r ? ratingColor(r) : FabricTheme.pillBg)
                                                .clipShape(Capsule())
                                                .contentShape(Capsule())
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }

                                // Fabric-style bottom action buttons
                                HStack(spacing: 6) {
                                    if let p = rec.audio.path, FileManager.default.fileExists(atPath: p) {
                                        Button("在文件夹中显示") {
                                            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: p)])
                                        }
                                        .buttonStyle(FabricOutlineButtonStyle())
                                    }
                                    Button("复用参数") {
                                        studio.selectRecord(rec)
                                    }
                                    .buttonStyle(FabricOutlineButtonStyle())
                                    .disabled(studio.busy)
                                }
                                HStack(spacing: 6) {
                                    if let p = rec.audio.path, FileManager.default.fileExists(atPath: p) {
                                        Button("另存为") {
                                            studio.saveAudioAtPath(p)
                                        }
                                        .buttonStyle(FabricOutlineButtonStyle())
                                    }
                                    Button("删除记录") {
                                        studio.deleteRecord(rec.id)
                                    }
                                    .buttonStyle(FabricOutlineButtonStyle(destructive: true))
                                }
                            }
                            .padding(.horizontal, 4)
                            .padding(.bottom, 4)
                        }
                    }
                }
            }
        }
    }

    private func infoRow(_ label: String, _ value: String) -> some View {
        HStack(spacing: 6) {
            Text(label)
                .font(.system(size: 11))
                .foregroundStyle(FabricTheme.muted)
                .frame(width: 44, alignment: .leading)
            Text(value)
                .font(.system(size: 11))
                .foregroundStyle(FabricTheme.ink)
                .lineLimit(1)
            Spacer()
        }
    }

    private func languageDropdown(selection: Binding<String>) -> some View {
        Menu {
            ForEach(kSupportedLanguages, id: \.self) { lang in
                Button(lang) { selection.wrappedValue = lang }
            }
        } label: {
            HStack(spacing: 3) {
                Text(selection.wrappedValue).font(.system(size: 11))
                Image(systemName: "chevron.down").font(.system(size: 8))
            }
            .foregroundStyle(FabricTheme.blue)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(FabricTheme.selectedRowBg)
            .clipShape(RoundedRectangle(cornerRadius: 6))
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
    }

    private func ratingColor(_ r: ListeningRating) -> Color {
        switch r {
        case .accepted: return FabricTheme.success
        case .pending: return FabricTheme.blue
        case .rejected: return FabricTheme.danger
        }
    }
}
