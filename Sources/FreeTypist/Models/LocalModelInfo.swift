import Foundation

public struct LocalModelInfo: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let sizeText: String
    public let expectedSizeBytes: Int64
    public let expectedSHA256: String?
    public let filename: String
    public let downloadURLString: String
    public let minRAMGigabytes: Int

    public init(
        id: String,
        name: String,
        sizeText: String,
        expectedSizeBytes: Int64 = 1_500_000_000,
        expectedSHA256: String? = nil,
        filename: String,
        downloadURLString: String,
        minRAMGigabytes: Int
    ) {
        self.id = id
        self.name = name
        self.sizeText = sizeText
        self.expectedSizeBytes = expectedSizeBytes
        self.expectedSHA256 = expectedSHA256
        self.filename = filename
        self.downloadURLString = downloadURLString
        self.minRAMGigabytes = minRAMGigabytes
    }

    public var displayName: String {
        "\(name) (\(sizeText))"
    }

    /// Keep inline generation responsive without using most of an 8 GB Mac's memory.
    public static func recommended(forMemoryGB memoryGB: Int, models: [LocalModelInfo] = catalog) -> LocalModelInfo {
        precondition(!models.isEmpty)
        let preferredID = memoryGB >= 24 ? "qwen-3.5-4b" : memoryGB >= 16 ? "qwen-3.5-2b" : "qwen-3.5-0.8b"
        return models.first { $0.id == preferredID }
            ?? models.first { $0.minRAMGigabytes <= memoryGB }
            ?? models[0]
    }

    // Pin both the Hugging Face revision and the Git LFS SHA-256 of the GGUF bytes.
    public static let catalog: [LocalModelInfo] = [
        LocalModelInfo(
            id: "qwen-3.5-0.8b",
            name: "Qwen 3.5 0.8B",
            sizeText: "0.53 GB",
            expectedSizeBytes: 532_517_120,
            expectedSHA256: "bd258782e35f7f458f8aced1adc053e6e92e89bc735ba3be89d38a06121dc517",
            filename: "Qwen3.5-0.8B-Q4_K_M.gguf",
            downloadURLString: "https://huggingface.co/unsloth/Qwen3.5-0.8B-GGUF/resolve/6ab461498e2023f6e3c1baea90a8f0fe38ab64d0/Qwen3.5-0.8B-Q4_K_M.gguf",
            minRAMGigabytes: 8
        ),
        LocalModelInfo(
            id: "qwen-3.5-2b",
            name: "Qwen 3.5 2B",
            sizeText: "1.28 GB",
            expectedSizeBytes: 1_280_835_840,
            expectedSHA256: "aaf42c8b7c3cab2bf3d69c355048d4a0ee9973d48f16c731c0520ee914699223",
            filename: "Qwen3.5-2B-Q4_K_M.gguf",
            downloadURLString: "https://huggingface.co/unsloth/Qwen3.5-2B-GGUF/resolve/f6d5376be1edb4d416d56da11e5397a961aca8ae/Qwen3.5-2B-Q4_K_M.gguf",
            minRAMGigabytes: 8
        ),
        LocalModelInfo(
            id: "qwen-3.5-4b",
            name: "Qwen 3.5 4B",
            sizeText: "2.74 GB",
            expectedSizeBytes: 2_740_937_888,
            expectedSHA256: "00fe7986ff5f6b463e62455821146049db6f9313603938a70800d1fb69ef11a4",
            filename: "Qwen3.5-4B-Q4_K_M.gguf",
            downloadURLString: "https://huggingface.co/unsloth/Qwen3.5-4B-GGUF/resolve/e87f176479d0855a907a41277aca2f8ee7a09523/Qwen3.5-4B-Q4_K_M.gguf",
            minRAMGigabytes: 16
        ),
        LocalModelInfo(
            id: "qwen-2.5-1.5b",
            name: "Qwen 2.5 1.5B",
            sizeText: "1.1 GB",
            expectedSizeBytes: 1_117_320_736,
            expectedSHA256: "6a1a2eb6d15622bf3c96857206351ba97e1af16c30d7a74ee38970e434e9407e",
            filename: "qwen2.5-1.5b-instruct-q4_k_m.gguf",
            downloadURLString: "https://huggingface.co/Qwen/Qwen2.5-1.5B-Instruct-GGUF/resolve/91cad51170dc346986eccefdc2dd33a9da36ead9/qwen2.5-1.5b-instruct-q4_k_m.gguf",
            minRAMGigabytes: 8
        ),
        LocalModelInfo(
            id: "llama-3.2-3b",
            name: "Llama 3.2 3B",
            sizeText: "2.0 GB",
            expectedSizeBytes: 2_019_377_696,
            expectedSHA256: "6c1a2b41161032677be168d354123594c0e6e67d2b9227c84f296ad037c728ff",
            filename: "llama-3.2-3b-instruct-q4_k_m.gguf",
            downloadURLString: "https://huggingface.co/bartowski/Llama-3.2-3B-Instruct-GGUF/resolve/5ab33fa94d1d04e903623ae72c95d1696f09f9e8/Llama-3.2-3B-Instruct-Q4_K_M.gguf",
            minRAMGigabytes: 16
        ),
        LocalModelInfo(
            id: "qwen-2.5-3b",
            name: "Qwen 2.5 3B",
            sizeText: "2.1 GB",
            expectedSizeBytes: 2_104_932_768,
            expectedSHA256: "626b4a6678b86442240e33df819e00132d3ba7dddfe1cdc4fbb18e0a9615c62d",
            filename: "qwen2.5-3b-instruct-q4_k_m.gguf",
            downloadURLString: "https://huggingface.co/Qwen/Qwen2.5-3B-Instruct-GGUF/resolve/7dabda4d13d513e3e842b20f0d435c732f172cbe/qwen2.5-3b-instruct-q4_k_m.gguf",
            minRAMGigabytes: 16
        ),
        LocalModelInfo(
            id: "llama-3.2-1b",
            name: "Llama 3.2 1B",
            sizeText: "0.8 GB",
            expectedSizeBytes: 807_694_464,
            expectedSHA256: "6f85a640a97cf2bf5b8e764087b1e83da0fdb51d7c9fab7d0fece9385611df83",
            filename: "llama-3.2-1b-instruct-q4_k_m.gguf",
            downloadURLString: "https://huggingface.co/bartowski/Llama-3.2-1B-Instruct-GGUF/resolve/067b946cf014b7c697f3654f621d577a3e3afd1c/Llama-3.2-1B-Instruct-Q4_K_M.gguf",
            minRAMGigabytes: 8
        )
    ]
}
