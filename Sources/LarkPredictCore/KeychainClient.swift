import Foundation
import Security

public enum KeychainError: Error, LocalizedError {
    case notFound(service: String, account: String)
    case invalidData
    case invalidInput(String)
    case saveFailed(service: String, status: Int32)
    case deleteFailed(service: String, status: Int32)

    public var errorDescription: String? {
        switch self {
        case .notFound(let service, let account):
            return "Keychain item not found for service=\(service), account=\(account)"
        case .invalidData:
            return "Keychain item data could not be decoded as UTF-8"
        case .invalidInput(let reason):
            return "Invalid Keychain input: \(reason)"
        case .saveFailed(let service, let status):
            return "Failed to save Keychain item for service=\(service) (code=\(status))"
        case .deleteFailed(let service, let status):
            return "Failed to delete Keychain item for service=\(service) (code=\(status))"
        }
    }
}

/// Reads and writes secrets in macOS Keychain at runtime without ever persisting or logging them.
public final class KeychainClient: @unchecked Sendable {
    private let lock = NSLock()
    private var cachedSecrets: [String: String] = [:]

    public init() {}

    public func loadSecret(service: String, account: String) throws -> String {
        let cacheKey = Self.cacheKey(service: service, account: account)
        lock.lock()
        if let cached = cachedSecrets[cacheKey], !cached.isEmpty {
            lock.unlock()
            return cached
        }
        lock.unlock()

        if let cliItem = readViaSecurityCLI(service: service, account: account) {
            cache(secret: cliItem, key: cacheKey)
            return cliItem
        }

        if let secItem = readViaSecItem(service: service, account: account) {
            cache(secret: secItem, key: cacheKey)
            return secItem
        }

        throw KeychainError.notFound(service: service, account: account)
    }

    public func hasSecret(service: String, account: String) -> Bool {
        (try? loadSecret(service: service, account: account)) != nil
    }

    /// Saves or updates a generic password item in the login Keychain via `/usr/bin/security -i` stdin + hex `-X`,
    /// ensuring the secret never appears in process arguments, shell history, files, or logs, and remains readable
    /// silently by `/usr/bin/security` without triggering macOS Keychain ACL prompts.
    public func saveSecret(_ secret: String, service: String, account: String) throws {
        let trimmedSecret = secret.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedSecret.isEmpty else {
            throw KeychainError.invalidInput("API Key 不能为空")
        }
        let command = try Self.buildSecurityInteractiveUpsertCommand(
            secret: trimmedSecret,
            service: service,
            account: account
        )

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        proc.arguments = ["-i"]

        let inPipe = Pipe()
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardInput = inPipe
        proc.standardOutput = outPipe
        proc.standardError = errPipe

        do {
            try proc.run()
            if let cmdData = command.data(using: .utf8) {
                inPipe.fileHandleForWriting.write(cmdData)
            }
            try? inPipe.fileHandleForWriting.close()
            proc.waitUntilExit()
        } catch {
            throw KeychainError.saveFailed(service: service, status: -1)
        }

        guard proc.terminationStatus == 0 else {
            throw KeychainError.saveFailed(service: service, status: proc.terminationStatus)
        }

        let key = Self.cacheKey(service: service, account: account)
        cache(secret: trimmedSecret, key: key)
    }

    /// Removes a generic password item from macOS Keychain (idempotent if already absent).
    public func deleteSecret(service: String, account: String) throws {
        let trimmedService = service.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedAccount = account.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedService.isEmpty else {
            throw KeychainError.invalidInput("service 不能为空")
        }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        var args = ["delete-generic-password", "-s", trimmedService]
        if !trimmedAccount.isEmpty {
            args.append(contentsOf: ["-a", trimmedAccount])
        }
        proc.arguments = args
        proc.standardOutput = Pipe()
        proc.standardError = Pipe()

        do {
            try proc.run()
            proc.waitUntilExit()
        } catch {
            throw KeychainError.deleteFailed(service: trimmedService, status: -1)
        }

        // Exit code 0 = deleted, 44 = errSecItemNotFound (already absent).
        if proc.terminationStatus != 0 && proc.terminationStatus != 44 {
            throw KeychainError.deleteFailed(service: trimmedService, status: proc.terminationStatus)
        }

        // Also clear any SecItem-owned duplicate if present.
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: trimmedService,
        ]
        if !trimmedAccount.isEmpty {
            query[kSecAttrAccount as String] = trimmedAccount
        }
        _ = SecItemDelete(query as CFDictionary)

        clearCache(service: trimmedService, account: trimmedAccount)
    }

    public func clearCache() {
        lock.lock()
        cachedSecrets.removeAll()
        lock.unlock()
    }

    public func clearCache(service: String, account: String) {
        let key = Self.cacheKey(service: service, account: account)
        lock.lock()
        cachedSecrets.removeValue(forKey: key)
        lock.unlock()
    }

    /// Builds a safe `/usr/bin/security -i` stdin command line with hex-encoded secret (`-X`) so arbitrary
    /// characters in API keys cannot break quoting and the secret never appears in `argv`.
    public static func buildSecurityInteractiveUpsertCommand(
        secret: String,
        service: String,
        account: String
    ) throws -> String {
        let cleanService = service.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanAccount = account.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanSecret = secret.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !cleanSecret.isEmpty else {
            throw KeychainError.invalidInput("API Key 不能为空")
        }
        guard !cleanService.isEmpty, !cleanAccount.isEmpty else {
            throw KeychainError.invalidInput("service 与 account 不能为空")
        }
        let forbidden = CharacterSet.newlines.union(CharacterSet(charactersIn: "\"\\"))
        guard cleanService.rangeOfCharacter(from: forbidden) == nil,
              cleanAccount.rangeOfCharacter(from: forbidden) == nil else {
            throw KeychainError.invalidInput("service 或 account 包含非法字符")
        }

        let hexSecret = Data(cleanSecret.utf8).map { String(format: "%02x", $0) }.joined()
        return "add-generic-password -U -a \"\(cleanAccount)\" -s \"\(cleanService)\" -T /usr/bin/security -X \(hexSecret)\n"
    }

    private static func cacheKey(service: String, account: String) -> String {
        "\(service)|\(account)"
    }

    private func cache(secret: String, key: String) {
        lock.lock()
        cachedSecrets[key] = secret
        lock.unlock()
    }

    private func readViaSecItem(service: String, account: String) -> String? {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        if !account.isEmpty {
            query[kSecAttrAccount as String] = account
        }

        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess,
              let data = result as? Data,
              let raw = String(data: data, encoding: .utf8) else {
            return nil
        }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private func readViaSecurityCLI(service: String, account: String) -> String? {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        var args = ["find-generic-password", "-s", service]
        if !account.isEmpty {
            args.append(contentsOf: ["-a", account])
        }
        args.append("-w")
        proc.arguments = args

        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe

        do {
            try proc.run()
            proc.waitUntilExit()
            guard proc.terminationStatus == 0 else { return nil }
            let data = outPipe.fileHandleForReading.readDataToEndOfFile()
            let trimmed = String(data: data, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return trimmed.isEmpty ? nil : trimmed
        } catch {
            return nil
        }
    }
}
