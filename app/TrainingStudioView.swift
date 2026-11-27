import SwiftUI
import AppKit

/// Clean, plain-language 4-step training workflow following
/// github.com/zacnami/gpt-sovits-character-voice
struct TrainingStudioView: View {
    @ObservedObject var studio: StudioEngine

    @State private var targetVariant: String = "v5dev"
    @State private var sovitsEpochs: Int = 4
    @State private var gptEpochs: Int = 10
    @State private var batchSize: Int = 1
    @State private var loraRank: Int = 8
    @State private var saveEveryEpoch: Int = 1
    @State private var trainGpt: Bool = true
    @State private var trainSovits: Bool = true
    @State private var emptyDropTargeted: Bool = false
    @State private var emptyBoxHovered: Bool = false
    @State private var goingForward: Bool = true
    @Namespace private var stepPillNS

    private let steps = [
        (1, "1. 准备和核对素材"),
        (2, "2. 提取声音特征"),
        (3, "3. 开始训练"),
        (4, "4. 保存和试听"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("训练")
                    .font(.system(size: 22, weight: .bold))
                    .foregroundStyle(FabricTheme.ink)
                if !studio.isDraft {
                    SoftTag(text: "当前角色：\(studio.selectedCharacter.name)", color: FabricTheme.blue)
                }
                Spacer()
                // Smooth sliding step switcher pill with per-step completion checkmarks
                HStack(spacing: 3) {
                    ForEach(steps, id: \.0) { idx, title in
                        SlidingPillButton(
                            title: title,
                            active: studio.trainingStage == idx,
                            showCheck: studio.isTrainingStepCompleted(idx),
                            namespace: stepPillNS
                        ) {
                            goingForward = idx >= studio.trainingStage
                            studio.advanceTrainingStage(to: idx)
                        }
                    }
                }
                .padding(3)
                .background(FabricTheme.pillBg)
                .clipShape(Capsule())
            }

            if studio.isDraft {
                FabricCard(padding: 40, radius: 12) {
                    VStack(spacing: 12) {
                        Image(systemName: "person.crop.circle.badge.plus")
                            .font(.system(size: 36, weight: .light))
                            .foregroundStyle(FabricTheme.blue)
                        Text("先选择一个角色，再开始训练")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(FabricTheme.ink)
                        Text("训练出来的声音会自动保存在对应角色名下，方便以后随时切换。")
                            .font(.system(size: 12.5))
                            .foregroundStyle(FabricTheme.muted)
                        Button("去「模型与角色」页新建或选择角色") {
                            studio.activeTab = .models
                        }
                        .buttonStyle(FabricPrimaryButtonStyle(enabled: true))
                        .padding(.top, 4)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                let stepTransition: AnyTransition = goingForward
                    ? .asymmetric(
                        insertion: .move(edge: .trailing).combined(with: .opacity),
                        removal: .move(edge: .leading).combined(with: .opacity)
                    )
                    : .asymmetric(
                        insertion: .move(edge: .leading).combined(with: .opacity),
                        removal: .move(edge: .trailing).combined(with: .opacity)
                    )
                ZStack {
                    switch studio.trainingStage {
                    case 1:
                        step1Materials.id(1).transition(stepTransition)
                    case 2:
                        step2Features.id(2).transition(stepTransition)
                    case 3:
                        step3Train.id(3).transition(stepTransition)
                    default:
                        step4Finish.id(4).transition(stepTransition)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
                .animation(.spring(response: 0.36, dampingFraction: 0.86), value: studio.trainingStage)
                .onChange(of: studio.trainingStage) { oldVal, newVal in
                    goingForward = newVal >= oldVal
                }
            }
        }
        .onAppear {
            targetVariant = studio.variant
            syncDefaults(targetVariant)
        }
    }

    private func syncDefaults(_ v: String) {
        if v == "v2Pro" {
            sovitsEpochs = 8
            gptEpochs = 15
            batchSize = 2
            saveEveryEpoch = 4
            trainGpt = true
            trainSovits = true
        } else {
            sovitsEpochs = 2
            gptEpochs = 0
            batchSize = 1
            loraRank = 8
            saveEveryEpoch = 1
            trainGpt = false
            trainSovits = true
        }
    }

    // MARK: - Step 1: 准备和核对素材

    private var step1Materials: some View {
        FabricCard(padding: 16, radius: 12) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("准备这个角色的清晰干声（建议每段 3 到 30 秒），并核对好每段对应的台词")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(FabricTheme.ink)
                        Text("原始音频会自动备份保存，不会损坏原文件。")
                            .font(.system(size: 11.5))
                            .foregroundStyle(FabricTheme.muted)
                    }
                    Spacer()
                    Button(studio.slicing ? "切分中..." : "切分长音频") { studio.sliceRawAudioFiles() }
                        .buttonStyle(FabricOutlineButtonStyle())
                        .disabled(studio.busy || studio.slicing)
                    Button("导入音频") { studio.selectTrainingSounds() }
                        .buttonStyle(FabricOutlineButtonStyle())
                        .disabled(studio.busy || studio.importingTraining)
                    Button("导入 .list") { studio.importListFile() }
                        .buttonStyle(FabricOutlineButtonStyle())
                        .disabled(studio.busy)
                    if studio.inventory.asrReady {
                        Button(studio.runningAsr ? "识别中..." : "自动语言识别") {
                            Task { await studio.runLocalAsr() }
                        }
                        .buttonStyle(FabricOutlineButtonStyle())
                        .disabled(studio.busy || studio.runningAsr || studio.training.samples.isEmpty)
                    }
                    Button("打开官方核对页") {
                        Task { await studio.openOfficialSubfixWebUI() }
                    }
                    .buttonStyle(FabricOutlineButtonStyle())
                    .disabled(studio.busy || studio.adoptedSamples.isEmpty)
                }

                ScrollView {
                    LazyVStack(spacing: 8) {
                        if studio.training.samples.isEmpty {
                            Button {
                                studio.selectTrainingSounds()
                            } label: {
                                VStack(spacing: 10) {
                                    Image(systemName: "waveform.badge.plus")
                                        .font(.system(size: 30, weight: .medium))
                                        .foregroundStyle(FabricTheme.blue)
                                    Text("还没有添加训练音频")
                                        .font(.system(size: 14, weight: .semibold))
                                        .foregroundStyle(FabricTheme.ink)
                                    Text("点击这里上传本地音频，或直接将音频拖到这里（也支持右上角「切分长音频」/「导入 .list」）")
                                        .font(.system(size: 12))
                                        .foregroundStyle(FabricTheme.muted)
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 56)
                                .background(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .fill(emptyDropTargeted || emptyBoxHovered ? FabricTheme.selectedRowBg : FabricTheme.fieldBg)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .stroke(
                                            emptyDropTargeted || emptyBoxHovered ? FabricTheme.blue.opacity(0.6) : FabricTheme.border,
                                            style: StrokeStyle(lineWidth: 1.2, dash: [6, 4])
                                        )
                                )
                                .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                            }
                            .buttonStyle(.plain)
                            .disabled(studio.busy || studio.importingTraining)
                            .animation(.easeOut(duration: 0.16), value: emptyBoxHovered)
                            .onHover { emptyBoxHovered = $0 }
                            .onDrop(of: [.fileURL], isTargeted: $emptyDropTargeted) { providers in
                                guard !studio.busy, !studio.importingTraining else { return false }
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
                                        Task { @MainActor in await studio.importTrainingSounds(collected) }
                                    }
                                }
                                return true
                            }
                        }

                        ForEach(studio.training.samples) { sample in
                            sampleRow(sample)
                        }
                    }
                }
                .frame(maxHeight: .infinity)

                Divider().overlay(FabricTheme.border)

                let totalSec = studio.adoptedSamples.reduce(0.0) { $0 + $1.duration }
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 8) {
                            SoftTag(text: "已选 \(studio.adoptedSamples.count) 条 · 共 \(String(format: "%.1f", totalSec / 60)) 分钟", color: FabricTheme.blue)
                            SoftTag(
                                text: studio.isCurrentMaterialApproved ? "素材已确认，可以训练" : "请先核对并确认素材",
                                color: studio.isCurrentMaterialApproved ? FabricTheme.success : FabricTheme.warning
                            )
                        }
                        if !studio.trainingMessage.isEmpty {
                            Text(studio.trainingMessage)
                                .font(.system(size: 11.5))
                                .foregroundStyle(FabricTheme.muted)
                                .lineLimit(2)
                        }
                    }
                    Spacer()
                    Button("跳过检查直接用") {
                        studio.approveCurrentMaterials(exempt: true)
                        goingForward = true
                        Task {
                            try? await Task.sleep(nanoseconds: 450_000_000)
                            studio.advanceTrainingStage(to: 2)
                        }
                    }
                    .buttonStyle(FabricOutlineButtonStyle())
                    .disabled(studio.adoptedSamples.count < 2)

                    Button("确认素材没问题，下一步 →") {
                        studio.approveCurrentMaterials(exempt: false)
                        goingForward = true
                        Task {
                            try? await Task.sleep(nanoseconds: 450_000_000)
                            studio.advanceTrainingStage(to: 2)
                        }
                    }
                    .buttonStyle(FabricPrimaryButtonStyle(enabled: studio.canStartTraining(requireApproval: false)))
                    .disabled(!studio.canStartTraining(requireApproval: false))
                }
            }
        }
    }

    private func sampleRow(_ sample: TrainingSample) -> some View {
        let skipped = sample.status == .excluded
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Button { studio.togglePlayback(URL(fileURLWithPath: sample.path)) } label: {
                    Image(systemName: studio.playing?.path == sample.path ? "pause.circle.fill" : "play.circle.fill")
                        .font(.system(size: 18))
                        .foregroundStyle(skipped ? FabricTheme.subtle : FabricTheme.blue)
                }
                .buttonStyle(.plain)

                Text(sample.uid.isEmpty ? "音频" : sample.uid)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(FabricTheme.muted)

                Text(URL(fileURLWithPath: sample.path).lastPathComponent)
                    .font(.system(size: 12))
                    .foregroundStyle(skipped ? FabricTheme.subtle : FabricTheme.ink)
                    .lineLimit(1)

                Text(String(format: "%.1f 秒", sample.duration))
                    .font(.system(size: 11))
                    .foregroundStyle((sample.duration >= 3 && sample.duration <= 30) ? FabricTheme.muted : FabricTheme.warning)

                Spacer()

                Picker("语言", selection: Binding(
                    get: { sample.language },
                    set: { v in
                        studio.editTraining { t in
                            if let i = t.samples.firstIndex(where: { $0.id == sample.id }) { t.samples[i].language = v }
                        }
                    }
                )) {
                    ForEach(kTrainingLanguages, id: \.0) { code, label in
                        Text(label).tag(code)
                    }
                }
                .labelsHidden()
                .frame(width: 78)

                Picker("状态", selection: Binding(
                    get: { sample.status },
                    set: { v in
                        studio.editTraining { t in
                            if let i = t.samples.firstIndex(where: { $0.id == sample.id }) { t.samples[i].status = v }
                        }
                    }
                )) {
                    ForEach(SampleStatus.allCases, id: \.self) { st in
                        Text(st.label).tag(st)
                    }
                }
                .labelsHidden()
                .frame(width: 82)

                Button {
                    studio.editTraining { $0.samples.removeAll { $0.id == sample.id } }
                } label: {
                    Image(systemName: "trash").font(.system(size: 11)).foregroundStyle(FabricTheme.subtle)
                }
                .buttonStyle(.plain)
            }

            TextField("填写这段音频里说的话（不要写竖线 |）", text: Binding(
                get: { sample.text },
                set: { v in
                    studio.editTraining { t in
                        if let i = t.samples.firstIndex(where: { $0.id == sample.id }) { t.samples[i].text = v }
                    }
                }
            ))
            .textFieldStyle(.plain)
            .font(.system(size: 12.5))
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color.white)
            .clipShape(RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).stroke(FabricTheme.border, lineWidth: 1))
            .opacity(skipped ? 0.5 : 1.0)
        }
        .padding(10)
        .background(FabricTheme.fieldBg)
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    // MARK: - Step 2: 提取声音特征

    private var step2Features: some View {
        FabricCard(padding: 20, radius: 12) {
            VStack(alignment: .leading, spacing: 16) {
                Text("选择要训练的模型版本，可以先单独检查特征是否都能正常提取")
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(FabricTheme.ink)

                HStack(spacing: 12) {
                    Text("训练哪个模型：").font(.system(size: 12.5)).foregroundStyle(FabricTheme.muted)
                    Picker("模型", selection: $targetVariant) {
                        ForEach(ModelVariant.allCases) { m in
                            Text(m.displayName).tag(m.rawValue)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .frame(width: 320)
                    .onChange(of: targetVariant) { _, nv in syncDefaults(nv) }
                    Spacer()
                }

                HStack(spacing: 12) {
                    featureCard("整理文字和读音", "把每段台词转成模型能看懂的读音信息", enabled: true)
                    featureCard("提取声音特点", "统一转成 32kHz 清晰音频，没改过的音频会自动复用缓存", enabled: true)
                    featureCard("提取说话人音色", "v2 Pro 专属，帮助模型更像这个角色", enabled: targetVariant == "v2Pro")
                    featureCard("提取语义节奏", "v2 Pro 专属，供语音节奏模型学习", enabled: targetVariant == "v2Pro")
                }

                if let job = studio.trainingJob {
                    progressBox(job)
                }

                Spacer()

                HStack {
                    Button("← 返回上一步") {
                        goingForward = false
                        studio.advanceTrainingStage(to: 1)
                    }
                        .buttonStyle(FabricOutlineButtonStyle())
                    Spacer()
                    Button("先检查提取特征") {
                        Task {
                            await studio.runTrainingPipeline(
                                mode: "features_only",
                                targetVariant: targetVariant,
                                sovitsEpochs: sovitsEpochs,
                                gptEpochs: gptEpochs,
                                batchSize: batchSize,
                                loraRank: loraRank,
                                saveEveryEpoch: saveEveryEpoch,
                                trainGpt: trainGpt,
                                trainSovits: trainSovits
                            )
                        }
                    }
                    .buttonStyle(FabricOutlineButtonStyle())
                    .disabled(!studio.canStartTraining(requireApproval: false))

                    Button("下一步：设置训练参数 →") {
                        goingForward = true
                        studio.advanceTrainingStage(to: 3)
                    }
                    .buttonStyle(FabricPrimaryButtonStyle(enabled: studio.isCurrentMaterialApproved))
                    .disabled(!studio.isCurrentMaterialApproved)
                }
            }
        }
    }

    private func featureCard(_ title: String, _ desc: String, enabled: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(enabled ? FabricTheme.ink : FabricTheme.subtle)
                Spacer()
                SoftTag(text: enabled ? "会执行" : "跳过", color: enabled ? FabricTheme.blue : FabricTheme.subtle)
            }
            Text(desc)
                .font(.system(size: 11.5))
                .foregroundStyle(FabricTheme.muted)
                .lineSpacing(3)
            Spacer(minLength: 0)
        }
        .padding(12)
        .frame(maxWidth: .infinity, minHeight: 100, alignment: .topLeading)
        .background(FabricTheme.fieldBg)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(FabricTheme.border, lineWidth: 1))
    }

    // MARK: - Step 3: 开始训练

    private var step3Train: some View {
        let totalSec = studio.adoptedSamples.reduce(0.0) { $0 + $1.duration }
        return HStack(alignment: .top, spacing: 16) {
            FabricCard(padding: 18, radius: 12) {
                VStack(alignment: .leading, spacing: 14) {
                    Text("训练设置")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(FabricTheme.ink)

                    Picker("模型", selection: $targetVariant) {
                        ForEach(ModelVariant.allCases) { m in
                            Text(m.displayName).tag(m.rawValue)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .onChange(of: targetVariant) { _, nv in syncDefaults(nv) }

                    Divider().overlay(FabricTheme.border)

                    if targetVariant == "v2Pro" {
                        Toggle("训练音色模型 (SoVITS)", isOn: $trainSovits).font(.system(size: 12.5))
                        if trainSovits {
                            Stepper("音色训练轮数：\(sovitsEpochs) 轮", value: $sovitsEpochs, in: 1...50).font(.system(size: 12))
                        }
                        Toggle("训练说话节奏 (GPT)", isOn: $trainGpt).font(.system(size: 12.5))
                        if trainGpt {
                            Stepper("节奏训练轮数：\(gptEpochs) 轮", value: $gptEpochs, in: 1...50).font(.system(size: 12))
                        }
                    } else {
                        Stepper("训练轮数：\(sovitsEpochs) 轮", value: $sovitsEpochs, in: 1...20).font(.system(size: 12.5))
                        Picker("微调大小 (LoRA)", selection: $loraRank) {
                            Text("标准（推荐）").tag(8)
                            Text("较大 (16)").tag(16)
                            Text("最大 (32)").tag(32)
                        }
                        .font(.system(size: 12))
                    }

                    Stepper("每批数量：\(batchSize)", value: $batchSize, in: 1...8).font(.system(size: 12))
                    Stepper("每 \(saveEveryEpoch) 轮保存一次", value: $saveEveryEpoch, in: 1...10).font(.system(size: 12))

                    Spacer()

                    HStack {
                        Button("← 上一步") {
                            goingForward = false
                            studio.advanceTrainingStage(to: 2)
                        }
                            .buttonStyle(FabricOutlineButtonStyle())
                        Spacer()
                        if studio.busy {
                            Button("停止训练") { Task { await studio.cancel() } }
                                .buttonStyle(FabricOutlineButtonStyle(destructive: true))
                        }
                        Button(studio.busy ? "训练中..." : "开始训练") {
                            Task {
                                await studio.runTrainingPipeline(
                                    mode: "train",
                                    targetVariant: targetVariant,
                                    sovitsEpochs: sovitsEpochs,
                                    gptEpochs: gptEpochs,
                                    batchSize: batchSize,
                                    loraRank: loraRank,
                                    saveEveryEpoch: saveEveryEpoch,
                                    trainGpt: trainGpt,
                                    trainSovits: trainSovits
                                )
                            }
                        }
                        .buttonStyle(FabricPrimaryButtonStyle(enabled: studio.canStartTraining(requireApproval: true)))
                        .disabled(!studio.canStartTraining(requireApproval: true))
                    }
                }
            }
            .frame(width: 320)

            FabricCard(padding: 18, radius: 12) {
                VStack(alignment: .leading, spacing: 12) {
                    Text("本次训练计划与进度")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(FabricTheme.ink)

                    VStack(alignment: .leading, spacing: 5) {
                        Text("角色：\(studio.selectedCharacter.name) · 模型：\(targetVariant) · 素材：\(studio.adoptedSamples.count) 条（约 \(String(format: "%.1f", totalSec / 60)) 分钟）")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(FabricTheme.ink)
                        Text("训练会自动在本地电脑完成，过程中可以随时点「停止训练」，已保存的结果不会丢失。")
                            .font(.system(size: 11.5))
                            .foregroundStyle(FabricTheme.muted)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(FabricTheme.fieldBg)
                    .clipShape(RoundedRectangle(cornerRadius: 9))

                    if let job = studio.trainingJob {
                        progressBox(job)
                    } else {
                        VStack(spacing: 8) {
                            Image(systemName: "waveform.path")
                                .font(.system(size: 24, weight: .light))
                                .foregroundStyle(FabricTheme.subtle)
                            Text("点击左侧「开始训练」后，这里会实时显示训练进度和日志。")
                                .font(.system(size: 12))
                                .foregroundStyle(FabricTheme.muted)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            }
            .frame(maxWidth: .infinity)
        }
    }

    private func progressBox(_ job: JobStatus) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                if job.status == "running" {
                    ProgressView().controlSize(.small).tint(FabricTheme.blue)
                } else {
                    Image(systemName: job.status == "complete" ? "checkmark.circle.fill" : "info.circle.fill")
                        .foregroundStyle(job.status == "complete" ? FabricTheme.success : FabricTheme.warning)
                }
                Text(job.stage ?? "正在处理...")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(FabricTheme.ink)
                Spacer()
                if let el = job.elapsed {
                    Text("已用 \(Int(el)) 秒").font(.system(size: 11.5)).foregroundStyle(FabricTheme.muted)
                }
                if let lp = job.logPath {
                    Button("查看完整日志") { NSWorkspace.shared.open(URL(fileURLWithPath: lp)) }
                        .buttonStyle(FabricOutlineButtonStyle())
                }
            }

            if let prog = job.progress {
                ProgressView(value: min(1.0, max(0.0, prog))).tint(FabricTheme.blue)
            }

            if let err = job.error, !err.isEmpty {
                Text(err).font(.system(size: 11.5)).foregroundStyle(FabricTheme.danger)
            }

            if let tail = job.logTail, !tail.isEmpty {
                ScrollView {
                    Text(tail)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(FabricTheme.ink)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                        .padding(10)
                }
                .frame(maxHeight: 200)
                .background(FabricTheme.fieldBg)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(FabricTheme.border, lineWidth: 1))
            }
        }
    }

    // MARK: - Step 4: 保存和试听

    private var step4Finish: some View {
        FabricCard(padding: 18, radius: 12) {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("训练完成后的声音文件")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(FabricTheme.ink)
                        Text("可以直接选中某个文件去「合成」页试听效果，也可以导出参考音频文件夹。")
                            .font(.system(size: 11.5))
                            .foregroundStyle(FabricTheme.muted)
                    }
                    Spacer()
                    Button("导出参考音频文件夹") {
                        Task { await studio.exportReferenceFolder() }
                    }
                    .buttonStyle(FabricPrimaryButtonStyle(enabled: !studio.adoptedSamples.isEmpty))
                    .disabled(studio.adoptedSamples.isEmpty)

                    Button("打开官方工具箱") {
                        let cmd = AppPaths.gsvRoot.appendingPathComponent("启动完整工具箱.command")
                        if FileManager.default.fileExists(atPath: cmd.path) {
                            NSWorkspace.shared.open(cmd)
                        } else {
                            NSWorkspace.shared.open(AppPaths.gsvRoot)
                        }
                    }
                    .buttonStyle(FabricOutlineButtonStyle())
                }

                if let refFolder = studio.training.lastReferenceExportFolder {
                    HStack {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(FabricTheme.success)
                        Text("参考音频已导出到：\(refFolder)").font(.system(size: 11.5)).lineLimit(1)
                        Spacer()
                        Button("在文件夹中显示") { NSWorkspace.shared.open(URL(fileURLWithPath: refFolder)) }
                            .buttonStyle(FabricOutlineButtonStyle())
                    }
                    .padding(10)
                    .background(FabricTheme.selectedRowBg)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                }

                Divider().overlay(FabricTheme.border)

                ScrollView {
                    LazyVStack(spacing: 8) {
                        if studio.training.runs.isEmpty {
                            Text("还没有训练记录。")
                                .font(.system(size: 12))
                                .foregroundStyle(FabricTheme.muted)
                                .padding(.vertical, 36)
                        }
                        ForEach(studio.training.runs, id: \.id) { run in
                            VStack(alignment: .leading, spacing: 8) {
                                HStack {
                                    SoftTag(text: run.variant ?? "模型", color: FabricTheme.blue)
                                    Text(run.stage ?? "")
                                        .font(.system(size: 12, weight: .medium))
                                        .foregroundStyle(FabricTheme.ink)
                                    Spacer()
                                    if let lp = run.logPath {
                                        Button("日志") { NSWorkspace.shared.open(URL(fileURLWithPath: lp)) }
                                            .buttonStyle(FabricOutlineButtonStyle())
                                    }
                                }
                                if let exports = run.exports, !exports.isEmpty {
                                    ForEach(exports) { ex in
                                        HStack {
                                            Text(ex.name)
                                                .font(.system(size: 12))
                                                .foregroundStyle(FabricTheme.ink)
                                            if let mb = ex.sizeMB {
                                                Text("\(String(format: "%.1f", mb)) MB")
                                                    .font(.system(size: 11))
                                                    .foregroundStyle(FabricTheme.muted)
                                            }
                                            Spacer()
                                            Button("使用这个声音去试听") {
                                                let v = run.variant ?? studio.variant
                                                studio.variant = v
                                                if ex.kind == "gpt" {
                                                    studio.selectedGptWeights[v] = ex.path
                                                } else {
                                                    studio.selectedSovitsWeights[v] = ex.path
                                                }
                                                studio.markDeliveryCompleted()
                                                withAnimation(FabricTheme.tabSpring) {
                                                    studio.activeTab = .synthesis
                                                }
                                            }
                                            .buttonStyle(FabricOutlineButtonStyle())
                                        }
                                    }
                                }
                            }
                            .padding(12)
                            .background(FabricTheme.fieldBg)
                            .clipShape(RoundedRectangle(cornerRadius: 10))
                        }
                    }
                }
            }
        }
    }
}
