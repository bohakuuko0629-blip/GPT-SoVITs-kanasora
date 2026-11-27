import Foundation

let kSupportedLanguages = ["中文", "日文", "英文", "粤语", "韩文", "中英混合", "日英混合", "多语种混合"]
let kTrainingLanguages = [("zh", "中文"), ("ja", "日文"), ("en", "英文"), ("yue", "粤语"), ("ko", "韩文")]
let kCutMethods = ["按标点切", "凑四句一切", "不切", "凑50字一切", "按中文句号切", "按英文句号切"]

enum WorkspaceTab: String, CaseIterable {
    case synthesis = "合成"
    case models = "模型与角色"
    case training = "训练"
    case settings = "设置"
}

enum ModelVariant: String, CaseIterable, Codable, Identifiable {
    case v2Pro = "v2Pro"
    case v5dev = "v5dev"
    case v5turbo = "v5turbo"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .v2Pro: return "v2 Pro"
        case .v5dev: return "v5 Dev"
        case .v5turbo: return "v5 Turbo"
        }
    }
}

struct WeightOption: Codable, Identifiable, Hashable {
    var name: String
    var path: String
    var source: String
    var sizeMB: Double?
    var id: String { path }
}

struct VariantWeights: Codable {
    var gpt: [WeightOption] = []
    var sovits: [WeightOption] = []
}

struct VariantStatus: Codable {
    var ready: Bool
}

struct LoadedModelInfo: Codable {
    var variant: String
    var gpt: String
    var sovits: String
}

struct ModelsInventory: Codable {
    var gsvRoot: String = ""
    var variants: [String: VariantStatus] = [:]
    var weights: [String: VariantWeights] = [:]
    var asrReady: Bool = false
    var loadedModel: LoadedModelInfo?
}

struct ExportedWeight: Codable, Identifiable {
    var kind: String
    var name: String
    var path: String
    var sizeMB: Double?
    var id: String { path }
}

struct JobStatus: Codable, Identifiable {
    var id: String?
    var status: String?
    var stage: String?
    var error: String?
    var path: String?
    var duration: Double?
    var elapsed: Double?
    var sampleRate: Int?
    var logPath: String?
    var logTail: String?
    var progress: Double?
    var variant: String?
    var runTag: String?
    var loadedGpt: String?
    var loadedSovits: String?
    var sovitsPath: String?
    var gptPath: String?
    var exports: [ExportedWeight]?
    var reusedCache: Int?
    var sampleCount: Int?
    var chunksTotal: Int?
    var retriesUsed: Int?
}

struct ReferencePreset: Codable, Identifiable {
    var id: String = UUID().uuidString
    var label: String
    var audioPath: String
    var prompt: String
    var language: String = "中文"
    var duration: Double = 0
}

struct VoiceSettings: Codable {
    var reference: String?
    var prompt: String = ""
    var text: String = ""
    var referenceLanguage: String = "中文"
    var textLanguage: String = "中文"
    var variant: String = "v5dev"
    var speed: Double = 1.0
    var topK: Int = 12
    var topP: Double = 0.92
    var temperature: Double = 0.85
    var sampleSteps: Int = 32
    var cfgRate: Double = 1.3
    var textSplitMethod: String = "按标点切"
    var antiOmission: Bool? = true
    var useFixedSeed: Bool = false
    var seed: Int = 42
    var selectedGptWeights: [String: String] = [:]
    var selectedSovitsWeights: [String: String] = [:]
}

enum ListeningRating: String, Codable, CaseIterable {
    case pending = "待评"
    case accepted = "接受"
    case rejected = "需改进"

    var friendlyLabel: String {
        switch self {
        case .pending: return "待听"
        case .accepted: return "满意"
        case .rejected: return "重来"
        }
    }
}

struct VoiceRecord: Codable, Identifiable {
    var id: String = UUID().uuidString
    var created: Date = Date()
    var settings: VoiceSettings
    var audio: JobStatus
    var rating: ListeningRating = .pending
    var listeningNote: String = ""
}

enum SampleStatus: String, Codable, CaseIterable {
    case adopted = "adopted"
    case doubtful = "doubtful"
    case excluded = "excluded"

    var label: String {
        switch self {
        case .adopted: return "使用"
        case .doubtful: return "待确认"
        case .excluded: return "跳过"
        }
    }
}

struct TrainingSample: Codable, Identifiable {
    var id: String = UUID().uuidString
    var uid: String = ""
    var path: String
    var text: String = ""
    var language: String = "zh"
    var duration: Double
    var status: SampleStatus = .adopted
    var note: String = ""
}

struct CharacterTraining: Codable {
    var samples: [TrainingSample] = []
    var materialApproved: Bool = false
    var materialExempt: Bool = false
    var approvedVersionHash: String = ""
    var featuresSyncedHash: String?
    var trainedVersionHash: String?
    var deliveryCompleted: Bool?
    var sovitsModels: [String: String] = [:]
    var gptModels: [String: String] = [:]
    var runs: [JobStatus] = []
    var lastReferenceExportFolder: String?
    var nextUidCounter: Int = 1
}

struct VoiceCharacter: Codable, Identifiable {
    var id: String = UUID().uuidString
    var name: String
    var note: String = ""
    var avatar: String?
    var settings: VoiceSettings = VoiceSettings()
    var references: [ReferencePreset] = []
    var result: JobStatus?
    var records: [VoiceRecord] = []
    var training: CharacterTraining = CharacterTraining()
}

struct CharacterLibrary: Codable {
    var version: Int = 2
    var characters: [VoiceCharacter] = []
    var draft: VoiceCharacter = VoiceCharacter(id: "draft", name: "临时工作台")
    var selected: String = "draft"
}

struct SliceResponse: Codable {
    struct Item: Codable {
        var path: String
        var name: String
        var duration: Double
    }
    var batchId: String
    var outputDir: String
    var rawDir: String
    var items: [Item]
}

struct AsrResponse: Codable {
    var transcripts: [String: String]
    var languages: [String: String]?
    var count: Int
    var engine: String?
}

struct ExportRefResponse: Codable {
    var folder: String
    var exported: Int
}

struct SubfixResponse: Codable {
    var url: String
    var listPath: String
    var pid: Int
}
