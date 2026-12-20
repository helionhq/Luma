import Foundation
import Observation
import Security
import os

/// Secure Keychain-backed store for Luma's personal API keys, with optional
/// build-time defaults injected via `Secrets.xcconfig` -> `Info.plist`.
@Observable
final class APIKeyStore {
    static let shared = APIKeyStore()

    private static let serviceName = "com.luma.finance.apikeys"
    private static let logger = Logger(subsystem: "com.luma.finance", category: "APIKeyStore")

    enum KeySlot: String, CaseIterable, Identifiable, Sendable {
        case nebius = "nebius"
        case assemblyAI = "assemblyai"
        case firecrawl = "firecrawl"
        case exa = "exa"
        case contextDev = "contextdev"

        var id: String { rawValue }

        var infoPlistKey: String {
            switch self {
            case .nebius: "LumaDefaultNebiusKey"
            case .assemblyAI: "LumaDefaultAssemblyAIKey"
            case .firecrawl: "LumaDefaultFirecrawlKey"
            case .exa: "LumaDefaultExaKey"
            case .contextDev: "LumaDefaultContextDevKey"
            }
        }

        var displayName: String {
            switch self {
            case .nebius: "Nebius Token Factory"
            case .assemblyAI: "AssemblyAI"
            case .firecrawl: "Firecrawl"
            case .exa: "Exa"
            case .contextDev: "Context.dev (Fallback)"
            }
        }

        var subtitle: String {
            switch self {
            case .nebius: "GLM 5.3 Flash (Vision + Reasoning + Tools)"
            case .assemblyAI: "Voice-to-text transcription"
            case .firecrawl: "Primary web logo & brand extraction"
            case .exa: "Brand search & favicon discovery"
            case .contextDev: "Last-resort logo lookup if others miss"
            }
        }
    }

    static let defaultModelID = "zai-org/GLM-5.3-Flash"
    static let defaultReasoningEffort = "high"

    static let recommendedModels: [(id: String, label: String)] = [
        ("zai-org/GLM-5.3-Flash", "GLM 5.3 Flash (Vision + Reasoning)"),
        ("zai-org/GLM-5.4", "GLM 5.4 (Flagship)"),
        ("zai-org/GLM-5.3", "GLM 5.3"),
        ("deepseek-ai/DeepSeek-V4.1-Flash-1017-fast", "DeepSeek V4.1 Flash")
    ]

    var nebiusKey: String = ""
    var assemblyAIKey: String = ""
    var firecrawlKey: String = ""
    var exaKey: String = ""
    var contextDevKey: String = ""

    var nebiusModelID: String {
        didSet { UserDefaults.standard.set(nebiusModelID, forKey: "luma.nebius.model.v2") }
    }

    var reasoningEffort: String {
        didSet { UserDefaults.standard.set(reasoningEffort, forKey: "luma.nebius.reasoning.v2") }
    }

    private init() {
        let defaults = UserDefaults.standard
        let savedModel = defaults.string(forKey: "luma.nebius.model.v2")
            ?? defaults.string(forKey: "luma.nebius.model")
        let savedReasoning = defaults.string(forKey: "luma.nebius.reasoning.v2")
            ?? defaults.string(forKey: "luma.nebius.reasoning")

        self.nebiusModelID = (savedModel?.isEmpty == false ? savedModel : nil) ?? Self.defaultModelID
        self.reasoningEffort = (savedReasoning?.isEmpty == false ? savedReasoning : nil) ?? Self.defaultReasoningEffort
        reloadFromStorage()
    }

    var hasLLMKey: Bool { !trimmed(nebiusKey).isEmpty }
    var hasSTTKey: Bool { !trimmed(assemblyAIKey).isEmpty }

    func value(for slot: KeySlot) -> String {
        switch slot {
        case .nebius: trimmed(nebiusKey)
        case .assemblyAI: trimmed(assemblyAIKey)
        case .firecrawl: trimmed(firecrawlKey)
        case .exa: trimmed(exaKey)
        case .contextDev: trimmed(contextDevKey)
        }
    }

    func setValue(_ newValue: String, for slot: KeySlot) {
        let cleaned = trimmed(newValue)
        switch slot {
        case .nebius: nebiusKey = cleaned
        case .assemblyAI: assemblyAIKey = cleaned
        case .firecrawl: firecrawlKey = cleaned
        case .exa: exaKey = cleaned
        case .contextDev: contextDevKey = cleaned
        }
        if cleaned.isEmpty {
            deleteKeychainValue(account: slot.rawValue)
        } else {
            saveKeychainValue(cleaned, account: slot.rawValue)
        }
    }

    /// Bulk-imports keys from a simple JSON object pasted on iPhone.
    /// Accepts keys: `nebius`, `assemblyai`, `firecrawl`, `exa`, `contextdev`.
    @discardableResult
    func importFromJSON(_ jsonString: String) -> Int {
        guard let data = jsonString.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return 0
        }
        var imported = 0
        let lowered = Dictionary(
            dict.map { ($0.key.lowercased(), $0.value) },
            uniquingKeysWith: { first, _ in first }
        )
        let mapping: [(KeySlot, [String])] = [
            (.nebius, ["nebius", "nebius_api_key", "tokenfactory"]),
            (.assemblyAI, ["assemblyai", "assembly_ai", "assemblyai_api_key"]),
            (.firecrawl, ["firecrawl", "firecrawl_api_key"]),
            (.exa, ["exa", "exa_api_key"]),
            (.contextDev, ["contextdev", "context_dev", "context.dev", "contextdev_api_key"])
        ]
        for (slot, aliases) in mapping {
            for alias in aliases {
                if let raw = lowered[alias] as? String, !trimmed(raw).isEmpty {
                    setValue(raw, for: slot)
                    imported += 1
                    break
                }
            }
        }
        return imported
    }

    func reloadFromStorage() {
        nebiusKey = loadEffectiveKey(for: .nebius)
        assemblyAIKey = loadEffectiveKey(for: .assemblyAI)
        firecrawlKey = loadEffectiveKey(for: .firecrawl)
        exaKey = loadEffectiveKey(for: .exa)
        contextDevKey = loadEffectiveKey(for: .contextDev)
    }

    private func loadEffectiveKey(for slot: KeySlot) -> String {
        if let stored = readKeychainValue(account: slot.rawValue), !stored.isEmpty {
            return stored
        }
        if let plistVal = Bundle.main.object(forInfoDictionaryKey: slot.infoPlistKey) as? String {
            let cleaned = trimmed(plistVal)
            // Ignore unexpanded build setting placeholders like $(LUMA_NEBIUS_API_KEY)
            if !cleaned.isEmpty, !cleaned.hasPrefix("$(") {
                return cleaned
            }
        }
        return ""
    }

    private func trimmed(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Keychain

    private func saveKeychainValue(_ value: String, account: String) {
        let data = Data(value.utf8)
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: Self.serviceName,
            kSecAttrAccount: account
        ]
        SecItemDelete(query as CFDictionary)

        var attributes = query
        attributes[kSecValueData] = data
        attributes[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(attributes as CFDictionary, nil)
        if status != errSecSuccess {
            Self.logger.error("Keychain save failed for \(account, privacy: .public): \(status)")
        }
    }

    private func readKeychainValue(account: String) -> String? {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: Self.serviceName,
            kSecAttrAccount: account,
            kSecReturnData: true,
            kSecMatchLimit: kSecMatchLimitOne
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    private func deleteKeychainValue(account: String) {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: Self.serviceName,
            kSecAttrAccount: account
        ]
        SecItemDelete(query as CFDictionary)
    }
}
