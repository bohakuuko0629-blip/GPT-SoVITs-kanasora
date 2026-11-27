import SwiftUI
import AppKit
import AVFoundation
import UniformTypeIdentifiers
import CryptoKit

enum AppPaths {
    static let gsvRootDefaultsKey = "kanasora.gsvRootPath"

    /// Portable data root:
    /// 1) If running next to a local dev workspace with an existing `data/` folder, preserve it.
    /// 2) Otherwise use standard macOS `~/Library/Application Support/GPT-SoVITS-Kanasora`.
    static var dataRoot: URL {
        let fm = FileManager.default
        let devData = fm.homeDirectoryForCurrentUser.appendingPathComponent("Documents/GPT-Sovits-カナソラ/data")
        if fm.fileExists(atPath: devData.appendingPathComponent("characters/library.json").path) {
            return devData
        }
        let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return appSupport.appendingPathComponent("GPT-SoVITS-Kanasora")
    }

    /// Locate bundled backend/server.py inside .app/Contents/Resources/backend/ (portable!)
    /// with fallback to sibling repo directory during local development.
    static var backendServerScript: URL {
        if let resURL = Bundle.main.resourceURL {
            let bundled = resURL.appendingPathComponent("backend/server.py")
            if FileManager.default.fileExists(atPath: bundled.path) {
                return bundled
            }
        }
        let dev = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Documents/GPT-Sovits-カナソラ/backend/server.py")
        return dev
    }

    /// Auto-discover or load user-selected GPT-SoVITS core installation directory
    static var gsvRoot: URL {
        get {
            let fm = FileManager.default
            if let saved = UserDefaults.standard.string(forKey: gsvRootDefaultsKey),
               !saved.isEmpty,
               fm.fileExists(atPath: saved) {
                return URL(fileURLWithPath: saved)
            }
            let candidates = [
                dataRoot.appendingPathComponent("GPT-SoVITS"),
                fm.homeDirectoryForCurrentUser.appendingPathComponent("Documents/GPT-SoVITS"),
                fm.homeDirectoryForCurrentUser.appendingPathComponent("GPT-SoVITS"),
            ]
            for c in candidates where fm.fileExists(atPath: c.appendingPathComponent(".venv/bin/python").path) {
                return c
            }
            return fm.homeDirectoryForCurrentUser.appendingPathComponent("Documents/GPT-SoVITS")
        }
        set {
            UserDefaults.standard.set(newValue.path, forKey: gsvRootDefaultsKey)
        }
    }
}

@MainActor
final class StudioEngine: NSObject, ObservableObject, AVAudioPlayerDelegate {
    static let shared = StudioEngine()

    @Published var ready = false
    @Published var busy = false
    @Published var importingTraining = false
    @Published var slicing = false
    @Published var runningAsr = false
    @Published var recognizingReference = false

    @Published var activeTab: WorkspaceTab = .synthesis
    @Published var trainingStage: Int = 1 // 1..4 following gpt-sovits-character-voice skill

    @Published var stage = "正在连接本地推理引擎…"
    @Published var error = ""
    @Published var trainingMessage = ""
    @Published var trainingJob: JobStatus?
    @Published var inventory = ModelsInventory()

    // Active synthesis bindings
    @Published var reference: URL?
    @Published var referenceDuration: Double = 0
    @Published var activeReferenceId: String?
    @Published var prompt: String = "" {
        didSet {
            if !restoring { syncActiveReferenceItem() }
            scheduleSave()
        }
    }
    @Published var text: String = "" { didSet { scheduleSave() } }
    @Published var referenceLanguage: String = "中文" {
        didSet {
            if !restoring { syncActiveReferenceItem() }
            scheduleSave()
        }
    }
    @Published var textLanguage: String = "中文" { didSet { scheduleSave() } }
    @Published var variant: String = "v5dev" {
        didSet {
            if !restoring {
                if variant == "v5dev" && sampleSteps < 16 { sampleSteps = 32; cfgRate = 1.3 }
                else if variant == "v5turbo" { sampleSteps = 4; cfgRate = 0.0 }
                scheduleSave()
            }
        }
    }
    @Published var speed: Double = 1.0 { didSet { scheduleSave() } }
    @Published var topK: Int = 12 { didSet { scheduleSave() } }
    @Published var topP: Double = 0.92 { didSet { scheduleSave() } }
    @Published var temperature: Double = 0.85 { didSet { scheduleSave() } }
    @Published var sampleSteps: Int = 32 { didSet { scheduleSave() } }
    @Published var cfgRate: Double = 1.3 { didSet { scheduleSave() } }
    @Published var textSplitMethod: String = "按标点切" { didSet { scheduleSave() } }
    @Published var antiOmission: Bool = true { didSet { scheduleSave() } }
    @Published var useFixedSeed: Bool = false { didSet { scheduleSave() } }
    @Published var seed: Int = 42 { didSet { scheduleSave() } }
    @Published var selectedGptWeights: [String: String] = [:] { didSet { scheduleSave() } }
    @Published var selectedSovitsWeights: [String: String] = [:] { didSet { scheduleSave() } }

    @Published var result: JobStatus?
    @Published var bars: [CGFloat] = []
    @Published var playing: URL?
    @Published var elapsed: Int = 0
    @Published var library = CharacterLibrary()
    @Published var librarySaveFailed = false
    @Published var searchQuery: String = ""

    private var restoring = true
    private var saveTimer: Timer?
    private var elapsedTimer: Timer?
    private var player: AVAudioPlayer?
    private var process: Process?
    private let token = UUID().uuidString
    private var port: Int = 0
    private var didStart = false
    private var shuttingDown = false

    private let dataRoot = AppPaths.dataRoot
    private var libraryRoot: URL { dataRoot.appendingPathComponent("characters") }
    private var libraryURL: URL { libraryRoot.appendingPathComponent("library.json") }
    @Published var gsvRootPath: String = AppPaths.gsvRoot.path
    @Published var needsEnvironmentSetup: Bool = false

    override init() {
        super.init()
        loadLibraryFromDisk()
        restoring = false
    }

    // MARK: - Computed Properties

    var currentVariantEnum: ModelVariant {
        ModelVariant(rawValue: variant) ?? .v5dev
    }

    var selectedCharacter: VoiceCharacter {
        library.characters.first(where: { $0.id == library.selected }) ?? library.draft
    }

    var isDraft: Bool { library.selected == "draft" }

    var filteredCharacters: [VoiceCharacter] {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return library.characters }
        return library.characters.filter {
            $0.name.localizedCaseInsensitiveContains(q) || $0.note.localizedCaseInsensitiveContains(q)
        }
    }

    var currentSettings: VoiceSettings {
        VoiceSettings(
            reference: reference?.path,
            prompt: prompt,
            text: text,
            referenceLanguage: referenceLanguage,
            textLanguage: textLanguage,
            variant: variant,
            speed: speed,
            topK: topK,
            topP: topP,
            temperature: temperature,
            sampleSteps: sampleSteps,
            cfgRate: cfgRate,
            textSplitMethod: textSplitMethod,
            antiOmission: antiOmission,
            useFixedSeed: useFixedSeed,
            seed: seed,
            selectedGptWeights: selectedGptWeights,
            selectedSovitsWeights: selectedSovitsWeights
        )
    }

    var training: CharacterTraining {
        selectedCharacter.training
    }

    var adoptedSamples: [TrainingSample] {
        training.samples.filter { $0.status != .excluded }
    }

    var currentMaterialHash: String {
        let joined = adoptedSamples.map { "\($0.uid)|\($0.path)|\($0.language)|\($0.text)" }.joined(separator: "\n")
        let digest = SHA256.hash(data: Data(joined.utf8))
        return digest.prefix(6).map { String(format: "%02x", $0) }.joined()
    }

    var isCurrentMaterialApproved: Bool {
        (training.materialApproved || training.materialExempt) && training.approvedVersionHash == currentMaterialHash && adoptedSamples.count >= 2
    }

    var isStep2FeaturesDone: Bool {
        isCurrentMaterialApproved && training.featuresSyncedHash == currentMaterialHash
    }

    var isStep3TrainingDone: Bool {
        isCurrentMaterialApproved && (
            training.trainedVersionHash == currentMaterialHash
            || training.runs.contains(where: { $0.status == "complete" && ($0.sovitsPath != nil || $0.gptPath != nil || $0.path != nil) })
        )
    }

    var isStep4DeliveryDone: Bool {
        training.deliveryCompleted == true || training.lastReferenceExportFolder != nil
    }

    func isTrainingStepCompleted(_ step: Int) -> Bool {
        switch step {
        case 1: return isCurrentMaterialApproved
        case 2: return isStep2FeaturesDone
        case 3: return isStep3TrainingDone
        case 4: return isStep4DeliveryDone
        default: return false
        }
    }

    func advanceTrainingStage(to target: Int) {
        withAnimation(.spring(response: 0.36, dampingFraction: 0.86)) {
            trainingStage = max(1, min(4, target))
        }
    }

    func markDeliveryCompleted() {
        editTraining { $0.deliveryCompleted = true }
        persistCharacter()
    }

    var canGenerate: Bool {
        ready && !busy && !importingTraining && reference != nil
            && !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func canStartTraining(requireApproval: Bool = true) -> Bool {
        guard ready, !busy, !importingTraining, !isDraft, !librarySaveFailed else { return false }
        guard adoptedSamples.count >= 2 else { return false }
        guard adoptedSamples.allSatisfy({ !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !$0.text.contains("|") }) else { return false }
        if requireApproval && !isCurrentMaterialApproved { return false }
        return true
    }

    // MARK: - Persistence

    private func loadLibraryFromDisk() {
        guard FileManager.default.fileExists(atPath: libraryURL.path) else { return }
        do {
            let data = try Data(contentsOf: libraryURL)
            library = try JSONDecoder().decode(CharacterLibrary.self, from: data)
            for idx in library.characters.indices {
                if library.characters[idx].note.localizedCaseInsensitiveContains("codex") {
                    library.characters[idx].note = ""
                }
            }
            if library.selected != "draft", !library.characters.contains(where: { $0.id == library.selected }) {
                library.selected = "draft"
            }
            restoreCharacter()
        } catch {
            librarySaveFailed = true
            self.error = "角色库读取失败，原文件已保留。请从帮助菜单检查 data/characters/library.json。"
        }
    }

    func scheduleSave() {
        guard !restoring, !librarySaveFailed else { return }
        saveTimer?.invalidate()
        saveTimer = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.persistCharacter() }
        }
    }

    func persistCharacter() {
        guard !restoring, !librarySaveFailed else { return }
        saveTimer?.invalidate()
        if isDraft {
            library.draft.settings = currentSettings
            library.draft.result = result
        } else if let idx = library.characters.firstIndex(where: { $0.id == library.selected }) {
            library.characters[idx].settings = currentSettings
            library.characters[idx].result = result
        }
        writeLibrary()
    }

    @discardableResult
    private func writeLibrary() -> Bool {
        guard !librarySaveFailed else { return false }
        do {
            try FileManager.default.createDirectory(at: libraryRoot, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(library)
            if FileManager.default.fileExists(atPath: libraryURL.path) {
                let prev = try Data(contentsOf: libraryURL)
                try prev.write(to: libraryRoot.appendingPathComponent("library.previous.json"), options: .atomic)
            }
            try data.write(to: libraryURL, options: .atomic)
            return true
        } catch {
            self.error = "角色库保存失败：" + error.localizedDescription
            return false
        }
    }

    private func managedCopy(_ source: URL, kind: String) throws -> URL {
        if source.standardizedFileURL.path.hasPrefix(libraryRoot.standardizedFileURL.path + "/") {
            return source
        }
        let folder = libraryRoot.appendingPathComponent(kind).appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let target = folder.appendingPathComponent(source.lastPathComponent)
        try FileManager.default.copyItem(at: source, to: target)
        return target
    }

    // MARK: - Character Management

    func selectCharacter(_ id: String) {
        guard !busy, !importingTraining, id != library.selected else { return }
        persistCharacter()
        stopPlayback()
        library.selected = id
        restoreCharacter()
        writeLibrary()
    }

    private func restoreCharacter() {
        restoring = true
        defer { restoring = false }
        let c = selectedCharacter
        applySettings(c.settings)
        // Migrate legacy single reference into references list if list is empty
        if c.references.isEmpty, let refPath = c.settings.reference, FileManager.default.fileExists(atPath: refPath) {
            let item = ReferencePreset(
                label: URL(fileURLWithPath: refPath).lastPathComponent,
                audioPath: refPath,
                prompt: c.settings.prompt,
                language: c.settings.referenceLanguage,
                duration: referenceDuration
            )
            if isDraft { library.draft.references = [item] }
            else if let idx = library.characters.firstIndex(where: { $0.id == library.selected }) {
                library.characters[idx].references = [item]
            }
            activeReferenceId = item.id
        } else if let match = selectedCharacter.references.first(where: { $0.audioPath == c.settings.reference }) {
            activeReferenceId = match.id
            prompt = match.prompt
            referenceLanguage = match.language
            if match.duration > 0 { referenceDuration = match.duration }
        } else if let first = selectedCharacter.references.first {
            activeReferenceId = first.id
            reference = URL(fileURLWithPath: first.audioPath)
            prompt = first.prompt
            referenceLanguage = first.language
            referenceDuration = first.duration
        } else {
            activeReferenceId = nil
        }
        result = c.result
        bars = []
        if let p = result?.path, FileManager.default.fileExists(atPath: p) {
            makeWaveform(URL(fileURLWithPath: p))
        } else {
            result = nil
        }
        error = ""
        trainingMessage = ""
        trainingJob = c.training.runs.first
        stage = ready ? "本地引擎就绪" : "正在启动本地引擎…"
    }

    private func applySettings(_ s: VoiceSettings) {
        reference = s.reference.map { URL(fileURLWithPath: $0) }
        referenceDuration = 0
        if let url = reference, FileManager.default.fileExists(atPath: url.path) {
            Task {
                let d = try? await AVURLAsset(url: url).load(.duration)
                if self.reference == url { self.referenceDuration = d?.seconds ?? 0 }
            }
        }
        prompt = s.prompt
        text = s.text
        referenceLanguage = s.referenceLanguage
        textLanguage = s.textLanguage
        variant = s.variant
        speed = s.speed
        topK = s.topK
        topP = s.topP
        temperature = s.temperature
        sampleSteps = s.sampleSteps
        cfgRate = s.cfgRate
        textSplitMethod = s.textSplitMethod
        antiOmission = s.antiOmission ?? true
        useFixedSeed = s.useFixedSeed
        seed = s.seed
        selectedGptWeights = s.selectedGptWeights
        selectedSovitsWeights = s.selectedSovitsWeights
    }

    @discardableResult
    func saveCharacter(name: String, note: String, avatar: URL?, create: Bool, editingId: String? = nil) -> Bool {
        guard !busy, !importingTraining, !librarySaveFailed else { return false }
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty else { return false }
        let targetId = editingId ?? (create ? nil : (isDraft ? nil : library.selected))
        let duplicate = library.characters.contains {
            $0.id != targetId && $0.name.localizedCaseInsensitiveCompare(cleanName) == .orderedSame
        }
        guard !duplicate else {
            error = "角色名称「\(cleanName)」已存在，请换一个名称。"
            return false
        }
        do {
            if let src = reference { reference = try managedCopy(src, kind: "audio") }
            let avatarPath = try avatar.map { try managedCopy($0, kind: "avatars").path }
            persistCharacter()
            if !create, let tid = targetId, let idx = library.characters.firstIndex(where: { $0.id == tid }) {
                library.characters[idx].name = cleanName
                library.characters[idx].note = note.trimmingCharacters(in: .whitespacesAndNewlines)
                library.characters[idx].avatar = avatarPath
            } else {
                let c = VoiceCharacter(
                    name: cleanName,
                    note: note.trimmingCharacters(in: .whitespacesAndNewlines),
                    avatar: avatarPath,
                    settings: currentSettings,
                    result: result,
                    records: isDraft ? selectedCharacter.records : []
                )
                library.characters.append(c)
                library.selected = c.id
            }
            return writeLibrary()
        } catch {
            self.error = "角色保存失败：" + error.localizedDescription
            return false
        }
    }

    func deleteCharacter(_ id: String) {
        guard !busy, id != "draft" else { return }
        library.characters.removeAll { $0.id == id }
        if library.selected == id {
            library.selected = library.characters.first?.id ?? "draft"
            restoreCharacter()
        }
        writeLibrary()
    }

    var currentReferences: [ReferencePreset] {
        selectedCharacter.references
    }

    private func editCurrentReferences(_ mutate: (inout [ReferencePreset]) -> Void) {
        guard !librarySaveFailed else { return }
        if isDraft {
            mutate(&library.draft.references)
        } else if let idx = library.characters.firstIndex(where: { $0.id == library.selected }) {
            mutate(&library.characters[idx].references)
        }
        scheduleSave()
    }

    private func syncActiveReferenceItem() {
        guard let aid = activeReferenceId else { return }
        editCurrentReferences { list in
            if let i = list.firstIndex(where: { $0.id == aid }) {
                list[i].prompt = prompt
                list[i].language = referenceLanguage
            }
        }
    }

    func applyReferencePreset(_ preset: ReferencePreset) {
        guard !busy else { return }
        let url = URL(fileURLWithPath: preset.audioPath)
        guard FileManager.default.fileExists(atPath: url.path) else {
            error = "该参考音频文件不存在。"
            return
        }
        restoring = true
        activeReferenceId = preset.id
        reference = url
        referenceDuration = preset.duration
        prompt = preset.prompt
        referenceLanguage = preset.language
        restoring = false
        if preset.duration <= 0 {
            Task {
                let d = (try? await AVURLAsset(url: url).load(.duration).seconds) ?? 0
                if self.activeReferenceId == preset.id { self.referenceDuration = d }
                self.editCurrentReferences { list in
                    if let i = list.firstIndex(where: { $0.id == preset.id }) { list[i].duration = d }
                }
            }
        }
        error = ""
        scheduleSave()
    }

    func removeReferencePreset(_ id: String) {
        guard !busy else { return }
        editCurrentReferences { $0.removeAll { $0.id == id } }
        if activeReferenceId == id {
            if let next = currentReferences.first {
                applyReferencePreset(next)
            } else {
                restoring = true
                activeReferenceId = nil
                reference = nil
                referenceDuration = 0
                prompt = ""
                restoring = false
            }
        }
        writeLibrary()
    }

    func updateRecordRating(recordId: String, rating: ListeningRating, note: String? = nil) {
        if isDraft {
            if let i = library.draft.records.firstIndex(where: { $0.id == recordId }) {
                library.draft.records[i].rating = rating
                if let n = note { library.draft.records[i].listeningNote = n }
            }
        } else if let cIdx = library.characters.firstIndex(where: { $0.id == library.selected }),
                  let rIdx = library.characters[cIdx].records.firstIndex(where: { $0.id == recordId }) {
            library.characters[cIdx].records[rIdx].rating = rating
            if let n = note { library.characters[cIdx].records[rIdx].listeningNote = n }
        }
        writeLibrary()
    }

    func deleteRecord(_ recordId: String) {
        if isDraft {
            library.draft.records.removeAll { $0.id == recordId }
        } else if let idx = library.characters.firstIndex(where: { $0.id == library.selected }) {
            library.characters[idx].records.removeAll { $0.id == recordId }
        }
        writeLibrary()
    }

    func selectRecord(_ record: VoiceRecord) {
        guard !busy else { return }
        stopPlayback()
        restoring = true
        applySettings(record.settings)
        result = record.audio
        bars = []
        if let p = result?.path, FileManager.default.fileExists(atPath: p) {
            makeWaveform(URL(fileURLWithPath: p))
        }
        restoring = false
        persistCharacter()
        activeTab = .synthesis
        stage = "已复用这条记录的参数"
    }

    // MARK: - Backend Lifecycle & HTTP

    func chooseGsvRootFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.message = "选择已安装的 GPT-SoVITS 核心目录（包含 .venv 与 GPT_SoVITS 文件夹）"
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in
                AppPaths.gsvRoot = url
                self.gsvRootPath = url.path
                self.needsEnvironmentSetup = false
                self.restartBackend()
            }
        }
    }

    func restartBackend() {
        if let task = process, task.isRunning {
            shuttingDown = true
            task.terminate()
        }
        process = nil
        didStart = false
        ready = false
        shuttingDown = false
        error = ""
        stage = "正在重新连接本地引擎..."
        Task { await self.start() }
    }

    func start() async {
        guard !didStart else { return }
        didStart = true

        let gsvRoot = AppPaths.gsvRoot
        gsvRootPath = gsvRoot.path
        let pythonURL = gsvRoot.appendingPathComponent(".venv/bin/python")
        let serverScript = AppPaths.backendServerScript

        guard FileManager.default.fileExists(atPath: pythonURL.path) else {
            needsEnvironmentSetup = true
            ready = false
            stage = "尚未配置 GPT-SoVITS 本地环境"
            error = "未找到 Python 运行环境（\(pythonURL.path)）。请运行项目自带的 setup.sh 一键配置，或在「设置」页选择已安装的 GPT-SoVITS 目录。"
            return
        }
        guard FileManager.default.fileExists(atPath: serverScript.path) else {
            needsEnvironmentSetup = true
            ready = false
            stage = "未找到后端服务脚本"
            error = "未找到后端文件：\(serverScript.path)"
            return
        }
        needsEnvironmentSetup = false

        let stateDir = dataRoot.appendingPathComponent("state")
        let logsDir = dataRoot.appendingPathComponent("logs")
        let connFile = stateDir.appendingPathComponent("connection.json")
        try? FileManager.default.createDirectory(at: stateDir, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: logsDir, withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: connFile)

        let task = Process()
        task.executableURL = pythonURL
        task.arguments = ["-u", serverScript.path, "--token", token]
        task.currentDirectoryURL = gsvRoot

        var env = ProcessInfo.processInfo.environment
        env["PATH"] = gsvRoot.appendingPathComponent(".venv/bin").path + ":/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        env["PYTHONUNBUFFERED"] = "1"
        env["GSV_ROOT"] = gsvRoot.path
        env["KANASORA_DATA_ROOT"] = dataRoot.path
        task.environment = env

        let logURL = logsDir.appendingPathComponent("studio.log")
        if !FileManager.default.fileExists(atPath: logURL.path) {
            FileManager.default.createFile(atPath: logURL.path, contents: nil)
        }
        if let fh = try? FileHandle(forWritingTo: logURL) {
            _ = try? fh.seekToEnd()
            task.standardOutput = fh
            task.standardError = fh
        }

        task.terminationHandler = { [weak self] _ in
            Task { @MainActor in
                guard let self = self, !self.shuttingDown else { return }
                self.ready = false
                self.busy = false
                self.elapsedTimer?.invalidate()
                self.stage = "本地服务已停止"
                self.error = "本地推理服务意外退出，请重新启动 App（日志见帮助菜单）。"
            }
        }

        process = task
        do {
            try task.run()
            for _ in 0..<600 {
                try await Task.sleep(nanoseconds: 100_000_000)
                if let data = try? Data(contentsOf: connFile),
                   let info = try? JSONSerialization.jsonObject(with: data) as? [String: Int],
                   info["pid"] == Int(task.processIdentifier),
                   let p = info["port"] {
                    port = p
                    let _: JobStatus = try await request("/health")
                    ready = true
                    stage = "本地引擎就绪"
                    await refreshModels()
                    return
                }
            }
            throw NSError(domain: "Kuroneko", code: 1, userInfo: [NSLocalizedDescriptionKey: "本地服务启动超时。"])
        } catch {
            self.error = error.localizedDescription
            stage = "启动失败"
        }
    }

    func shutdown() {
        persistCharacter()
        shuttingDown = true
        player?.stop()
        if let task = process, task.isRunning {
            task.terminate()
            let pid = task.processIdentifier
            DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
                if kill(pid, 0) == 0 { kill(pid, SIGKILL) }
            }
        }
    }

    func refreshModels() async {
        guard ready else { return }
        if let inv: ModelsInventory = try? await request("/models") {
            inventory = inv
        }
    }

    func request<T: Decodable>(_ endpoint: String, body: [String: Any]? = nil, timeout: TimeInterval = 60) async throws -> T {
        var req = URLRequest(url: URL(string: "http://127.0.0.1:\(port)\(endpoint)")!)
        req.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        req.timeoutInterval = timeout
        if let body = body {
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (data, response) = try await URLSession.shared.data(for: req)
        if let http = response as? HTTPURLResponse, http.statusCode >= 400 {
            let msg = (try? JSONDecoder().decode(JobStatus.self, from: data))?.error ?? "请求失败（HTTP \(http.statusCode)）"
            throw NSError(domain: "Kuroneko", code: http.statusCode, userInfo: [NSLocalizedDescriptionKey: msg])
        }
        return try JSONDecoder().decode(T.self, from: data)
    }

    // MARK: - Audio & Synthesis

    func selectReference() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audio]
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.message = "上传参考音频（可多选，最多 7 条，建议每条 3–10 秒清晰单人声）"
        panel.begin { response in
            if response == .OK, !panel.urls.isEmpty {
                Task { @MainActor in await self.addReferenceAudios(panel.urls) }
            }
        }
    }

    func addReferenceAudios(_ urls: [URL]) async {
        guard !busy else { return }
        let remaining = max(0, 7 - currentReferences.count)
        if remaining == 0 {
            error = "参考音频最多支持 7 条，请先删除不需要的音频后再上传。"
            return
        }
        var firstAdded: ReferencePreset?
        for url in urls.prefix(remaining) {
            do {
                let saved = try managedCopy(url, kind: "audio")
                let dur = (try? await AVURLAsset(url: saved).load(.duration).seconds) ?? 0
                let item = ReferencePreset(
                    label: saved.lastPathComponent,
                    audioPath: saved.path,
                    prompt: "",
                    language: "中文",
                    duration: dur.isFinite ? dur : 0
                )
                editCurrentReferences { $0.append(item) }
                if firstAdded == nil { firstAdded = item }
            } catch {
                self.error = "无法导入参考音频：" + error.localizedDescription
            }
        }
        if urls.count > remaining {
            error = "参考音频最多保留 7 条，超出部分已跳过。"
        } else {
            error = ""
        }
        if let first = firstAdded {
            applyReferencePreset(first)
        }
        writeLibrary()
    }

    func recognizeReferenceAudio() async {
        guard ready, !busy, !recognizingReference, !currentReferences.isEmpty else { return }
        // Recognize all reference audios with empty prompt; if all have text, re-recognize the selected one
        var targets = currentReferences.filter { $0.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        if targets.isEmpty, let aid = activeReferenceId, let cur = currentReferences.first(where: { $0.id == aid }) {
            targets = [cur]
        }
        guard !targets.isEmpty else { return }

        recognizingReference = true
        error = ""
        stage = "正在自动语音识别 \(targets.count) 条参考音频..."
        defer { recognizingReference = false }
        do {
            let payload: [[String: Any]] = targets.map { ["id": $0.id, "path": $0.audioPath] }
            let res: AsrResponse = try await request("/asr", body: ["samples": payload], timeout: 300)
            let langMap = ["zh": "中文", "ja": "日文", "en": "英文", "ko": "韩文", "yue": "粤语"]
            editCurrentReferences { list in
                for i in list.indices {
                    let rid = list[i].id
                    if let txt = res.transcripts[rid], !txt.isEmpty {
                        list[i].prompt = txt
                    }
                    if let code = res.languages?[rid], let mapped = langMap[code] {
                        list[i].language = mapped
                    }
                }
            }
            // Refresh active editor fields from updated item
            if let aid = activeReferenceId, let updated = currentReferences.first(where: { $0.id == aid }) {
                restoring = true
                prompt = updated.prompt
                referenceLanguage = updated.language
                restoring = false
            }
            writeLibrary()
            stage = "已完成 \(res.count) 条参考音频语音识别"
        } catch {
            self.error = "自动语音识别失败：" + error.localizedDescription
            stage = "识别未完成"
        }
    }

    func togglePlayback(_ url: URL) {
        if playing == url {
            player?.pause()
            playing = nil
            return
        }
        do {
            if player?.url == url {
                player?.play()
                playing = url
                return
            }
            player?.stop()
            player = try AVAudioPlayer(contentsOf: url)
            player?.delegate = self
            player?.play()
            playing = url
        } catch {
            self.error = "无法播放音频：" + error.localizedDescription
        }
    }

    func stopPlayback() {
        player?.stop()
        playing = nil
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in self.playing = nil }
    }

    func generate() async {
        guard canGenerate, let ref = reference else { return }
        busy = true
        error = ""
        stage = "正在提交合成任务…"
        elapsed = 0
        stopPlayback()
        persistCharacter()

        elapsedTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.elapsed += 1 }
        }
        defer {
            busy = false
            elapsedTimer?.invalidate()
        }

        do {
            let auxPaths = currentReferences
                .filter { $0.id != activeReferenceId && $0.audioPath != ref.path }
                .map { $0.audioPath }
            let body: [String: Any] = [
                "reference": ref.path,
                "auxReferences": auxPaths,
                "prompt": prompt,
                "text": text,
                "variant": variant,
                "referenceLanguage": referenceLanguage,
                "textLanguage": textLanguage,
                "speed": speed,
                "topK": topK,
                "topP": topP,
                "temperature": temperature,
                "sampleSteps": sampleSteps,
                "cfgRate": cfgRate,
                "textSplitMethod": textSplitMethod,
                "antiOmission": antiOmission,
                "seed": useFixedSeed ? seed : -1,
                "gptWeight": selectedGptWeights[variant] ?? "",
                "sovitsWeight": selectedSovitsWeights[variant] ?? "",
            ]
            let sub: JobStatus = try await request("/generate", body: body)
            guard let jobId = sub.id else { throw URLError(.badServerResponse) }

            while true {
                try await Task.sleep(nanoseconds: 500_000_000)
                let job: JobStatus = try await request("/jobs/" + jobId)
                stage = job.stage ?? "正在合成"
                if job.status == "complete" {
                    result = job
                    if let p = job.path { makeWaveform(URL(fileURLWithPath: p)) }
                    let record = VoiceRecord(settings: currentSettings, audio: job)
                    if isDraft {
                        library.draft.records.insert(record, at: 0)
                    } else if let idx = library.characters.firstIndex(where: { $0.id == library.selected }) {
                        library.characters[idx].records.insert(record, at: 0)
                    }
                    persistCharacter()
                    await refreshModels()
                    return
                }
                if job.status == "cancelled" {
                    stage = "已停止"
                    return
                }
                if job.status == "error" {
                    error = job.error ?? "合成失败"
                    stage = "合成未完成"
                    return
                }
            }
        } catch {
            self.error = error.localizedDescription
            stage = "合成未完成"
        }
    }

    func cancel() async {
        stage = "正在停止，请稍候…"
        let _: JobStatus? = try? await request("/cancel", body: [:])
    }

    func saveAudioAtPath(_ path: String) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.wav]
        panel.nameFieldStringValue = "\(selectedCharacter.name)-\(variant)-" + URL(fileURLWithPath: path).lastPathComponent
        panel.begin { response in
            guard response == .OK, let dst = panel.url else { return }
            do {
                let data = try Data(contentsOf: URL(fileURLWithPath: path))
                try data.write(to: dst, options: .atomic)
            } catch {
                Task { @MainActor in self.error = "保存音频失败：" + error.localizedDescription }
            }
        }
    }

    func saveResultAudio() {
        guard let p = result?.path else { return }
        saveAudioAtPath(p)
    }

    func makeWaveform(_ url: URL) {
        guard let file = try? AVAudioFile(forReading: url),
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)),
              (try? file.read(into: buffer)) != nil,
              let ch = buffer.floatChannelData?[0] else {
            bars = []
            return
        }
        let count = Int(buffer.frameLength)
        guard count > 0 else { bars = []; return }
        bars = (0..<68).map { idx in
            let s = idx * count / 68
            let e = max(s + 1, (idx + 1) * count / 68)
            var peak: Float = 0
            for pos in s..<min(e, count) { peak = max(peak, abs(ch[pos])) }
            return CGFloat(max(0.08, min(1.0, peak * 1.65)))
        }
    }

    // MARK: - Skill-Aligned Training Operations

    func editTraining(_ mutate: (inout CharacterTraining) -> Void) {
        guard !isDraft, !librarySaveFailed,
              let idx = library.characters.firstIndex(where: { $0.id == library.selected }) else { return }
        mutate(&library.characters[idx].training)
        scheduleSave()
    }

    func approveCurrentMaterials(exempt: Bool = false) {
        let hash = currentMaterialHash
        editTraining { t in
            t.materialApproved = !exempt
            t.materialExempt = exempt
            t.approvedVersionHash = hash
        }
        persistCharacter()
        trainingMessage = exempt
            ? "已记录当前素材版本（#\(hash)）明确免检，可进入特征同步与训练。"
            : "已确认采用当前素材版本（#\(hash) · 共 \(adoptedSamples.count) 条），可进入特征同步与训练。"
    }

    func selectTrainingSounds() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audio]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.message = "批量选择角色清晰干声（建议 3–30 秒，原件将被安全复制保留）"
        panel.begin { response in
            if response == .OK {
                Task { @MainActor in await self.importTrainingSounds(panel.urls) }
            }
        }
    }

    func importTrainingSounds(_ urls: [URL], defaultLang: String = "zh") async {
        guard !busy, !importingTraining, !isDraft, !librarySaveFailed else { return }
        importingTraining = true
        defer { importingTraining = false }
        var added: [TrainingSample] = []
        var warnings: [String] = []
        var counter = training.nextUidCounter

        for url in urls {
            do {
                let dur = try await AVURLAsset(url: url).load(.duration).seconds
                guard dur.isFinite, dur >= 1.5, dur <= 30.0 else {
                    warnings.append("\(url.lastPathComponent)（\(String(format: "%.1f", dur))s，超出 1.5–30s，建议先切分）")
                    continue
                }
                let saved = try managedCopy(url, kind: "training-audio")
                let uid = String(format: "u%04d", counter)
                counter += 1
                added.append(TrainingSample(uid: uid, path: saved.path, text: "", language: defaultLang, duration: dur))
            } catch {
                warnings.append("\(url.lastPathComponent)：读取失败")
            }
        }
        editTraining {
            $0.samples.append(contentsOf: added)
            $0.nextUidCounter = counter
        }
        persistCharacter()
        trainingMessage = "已导入 \(added.count) 条素材。" + (warnings.isEmpty ? "" : "\n跳过：" + warnings.joined(separator: "；"))
    }

    func sliceRawAudioFiles() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audio]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.message = "选择需要切分的长音频（原件将完整保留在 raw/ 目录）"
        panel.begin { response in
            if response == .OK {
                Task { @MainActor in await self.runSlicer(urls: panel.urls) }
            }
        }
    }

    func runSlicer(urls: [URL]) async {
        guard ready, !busy, !slicing, !isDraft else { return }
        slicing = true
        trainingMessage = "正在使用官方 slicer2 切分长音频…"
        defer { slicing = false }
        do {
            let res: SliceResponse = try await request(
                "/slice",
                body: ["characterId": library.selected, "files": urls.map { $0.path }],
                timeout: 600
            )
            var counter = training.nextUidCounter
            var added: [TrainingSample] = []
            for item in res.items where item.duration >= 2.0 && item.duration <= 30.0 {
                let uid = String(format: "u%04d", counter)
                counter += 1
                added.append(TrainingSample(uid: uid, path: item.path, text: "", language: "zh", duration: item.duration))
            }
            editTraining {
                $0.samples.append(contentsOf: added)
                $0.nextUidCounter = counter
            }
            persistCharacter()
            trainingMessage = "切分完成：共生成 \(res.items.count) 段，已自动纳入 \(added.count) 段有效片段（2–30s），原件已保护在 raw/ 目录。"
        } catch {
            trainingMessage = "切分失败：" + error.localizedDescription
        }
    }

    func runLocalAsr(specificSamples: [TrainingSample]? = nil) async {
        guard ready, !busy, !runningAsr, !isDraft else { return }
        let targets = specificSamples ?? training.samples.filter {
            $0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.status != .excluded
        }
        guard !targets.isEmpty else {
            trainingMessage = "所有素材都已有台词。"
            return
        }
        runningAsr = true
        trainingMessage = "正在自动识别 \(targets.count) 条音频的语言与台词（中/日/英/韩）..."
        defer { runningAsr = false }
        do {
            let payload: [[String: Any]] = targets.map { ["id": $0.id, "path": $0.path] }
            let res: AsrResponse = try await request("/asr", body: ["samples": payload], timeout: 600)
            editTraining { t in
                for i in t.samples.indices {
                    let sid = t.samples[i].id
                    if let txt = res.transcripts[sid], !txt.isEmpty {
                        t.samples[i].text = txt
                    }
                    if let lang = res.languages?[sid], ["zh", "ja", "en", "yue", "ko"].contains(lang) {
                        t.samples[i].language = lang
                    }
                }
            }
            persistCharacter()
            let engineName = res.engine ?? "本地语音识别"
            trainingMessage = "已自动识别 \(res.count) 条台词与语言（\(engineName)），请检查无误后确认。"
        } catch {
            trainingMessage = "自动语言识别失败：" + error.localizedDescription
        }
    }

    func importListFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.plainText, UTType(filenameExtension: "list") ?? .text]
        panel.allowsMultipleSelection = false
        panel.message = "导入 GPT-SoVITS 原生 .list 文件（格式：音频路径|说话人|语言|台词）"
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in
                await self.parseListFile(url)
            }
        }
    }

    private func parseListFile(_ url: URL) async {
        guard let content = try? String(contentsOf: url, encoding: .utf8) else {
            trainingMessage = "无法读取 .list 文件。"
            return
        }
        var counter = training.nextUidCounter
        var added: [TrainingSample] = []
        let baseDir = url.deletingLastPathComponent()
        for rawLine in content.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty { continue }
            let parts = line.split(separator: "|", maxSplits: 3).map(String.init)
            guard parts.count == 4 else { continue }
            var wavURL = URL(fileURLWithPath: parts[0])
            if !FileManager.default.fileExists(atPath: wavURL.path) {
                wavURL = baseDir.appendingPathComponent(parts[0])
            }
            guard FileManager.default.fileExists(atPath: wavURL.path) else { continue }
            let dur = (try? await AVURLAsset(url: wavURL).load(.duration).seconds) ?? 5.0
            let uid = String(format: "u%04d", counter)
            counter += 1
            let lang = ["zh", "ja", "en", "yue", "ko"].contains(parts[2].lowercased()) ? parts[2].lowercased() : "zh"
            added.append(TrainingSample(uid: uid, path: wavURL.path, text: parts[3], language: lang, duration: dur))
        }
        editTraining {
            $0.samples.append(contentsOf: added)
            $0.nextUidCounter = counter
        }
        persistCharacter()
        trainingMessage = "已从 .list 导入 \(added.count) 条标注素材。"
    }

    func openOfficialSubfixWebUI() async {
        guard ready, !isDraft else { return }
        do {
            let samples: [[String: Any]] = adoptedSamples.map {
                ["id": $0.id, "uid": $0.uid, "path": $0.path, "text": $0.text, "language": $0.language]
            }
            let res: SubfixResponse = try await request("/open-subfix", body: ["characterId": library.selected, "samples": samples])
            trainingMessage = "官方标注审核页已启动：\(res.url)（PID \(res.pid)）"
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            if let u = URL(string: res.url) { NSWorkspace.shared.open(u) }
        } catch {
            trainingMessage = "启动官方审核页失败：" + error.localizedDescription
        }
    }

    func exportReferenceFolder() async {
        guard ready, !isDraft else { return }
        do {
            let samples: [[String: Any]] = adoptedSamples.map {
                ["id": $0.id, "uid": $0.uid, "path": $0.path, "text": $0.text, "language": $0.language, "duration": $0.duration]
            }
            let res: ExportRefResponse = try await request("/export-references", body: ["characterName": selectedCharacter.name, "samples": samples])
            editTraining {
                $0.lastReferenceExportFolder = res.folder
                $0.deliveryCompleted = true
            }
            persistCharacter()
            trainingMessage = "已导出 \(res.exported) 条 3–10s 参考音频与同名 .txt 台词至独立参考文件夹。"
            NSWorkspace.shared.open(URL(fileURLWithPath: res.folder))
        } catch {
            trainingMessage = "导出参考文件夹失败：" + error.localizedDescription
        }
    }

    func runTrainingPipeline(
        mode: String, // "features_only" or "train"
        targetVariant: String,
        sovitsEpochs: Int,
        gptEpochs: Int,
        batchSize: Int,
        loraRank: Int,
        saveEveryEpoch: Int,
        trainGpt: Bool,
        trainSovits: Bool
    ) async {
        guard canStartTraining(requireApproval: mode == "train") else { return }
        busy = true
        stopPlayback()
        error = ""
        trainingMessage = mode == "features_only" ? "正在同步差异化特征…" : "正在启动 \(targetVariant) 微调训练…"
        persistCharacter()
        defer { busy = false }

        do {
            let samples: [[String: Any]] = training.samples.map {
                ["id": $0.id, "uid": $0.uid, "path": $0.path, "text": $0.text, "language": $0.language, "status": $0.status.rawValue]
            }
            let body: [String: Any] = [
                "character": library.selected,
                "characterName": selectedCharacter.name,
                "variant": targetVariant,
                "mode": mode,
                "materialApproved": mode == "features_only" ? true : isCurrentMaterialApproved,
                "materialVersion": currentMaterialHash,
                "sovitsEpochs": sovitsEpochs,
                "gptEpochs": gptEpochs,
                "batchSize": batchSize,
                "loraRank": loraRank,
                "saveEveryEpoch": saveEveryEpoch,
                "trainGpt": trainGpt,
                "trainSovits": trainSovits,
                "samples": samples,
            ]
            var job: JobStatus = try await request("/train", body: body)
            guard let jobId = job.id else { throw URLError(.badServerResponse) }
            trainingJob = job
            editTraining { $0.runs.insert(job, at: 0) }
            persistCharacter()

            while true {
                try await Task.sleep(nanoseconds: 1_000_000_000)
                let log = trainingJob?.logPath
                job = try await request("/jobs/" + jobId)
                if job.logPath == nil { job.logPath = log }
                trainingJob = job
                stage = job.stage ?? "训练进行中"

                if job.status != "running" {
                    let completedHash = currentMaterialHash
                    editTraining { t in
                        if let i = t.runs.firstIndex(where: { $0.id == jobId }) { t.runs[i] = job }
                        if job.status == "complete" {
                            t.featuresSyncedHash = completedHash
                            if mode == "train" {
                                t.trainedVersionHash = completedHash
                                if let sp = job.sovitsPath ?? job.path {
                                    t.sovitsModels[targetVariant] = sp
                                    selectedSovitsWeights[targetVariant] = sp
                                }
                                if let gp = job.gptPath {
                                    t.gptModels[targetVariant] = gp
                                    selectedGptWeights[targetVariant] = gp
                                }
                            }
                        }
                    }
                    persistCharacter()
                    await refreshModels()
                    trainingMessage = job.error ?? job.stage ?? "任务结束"
                    if job.status == "complete" {
                        // Brief pause so the green checkmark pops in visibly before smoothly sliding to next step
                        try? await Task.sleep(nanoseconds: 550_000_000)
                        if mode == "features_only" && trainingStage == 2 {
                            advanceTrainingStage(to: 3)
                        } else if mode == "train" {
                            advanceTrainingStage(to: 4)
                        }
                    }
                    return
                }
            }
        } catch {
            trainingMessage = "训练请求失败：" + error.localizedDescription
        }
    }
}
