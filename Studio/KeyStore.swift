import CryptoKit
import Darwin
import Foundation
import LocalAuthentication
import Security

struct KeyStore {
    private struct SealedCredential: Codable {
        // CryptoKit returns a device-wrapped key reference for Secure Enclave keys.
        let wrappedPrivateKey: Data
        let encapsulatedKey: Data
        let ciphertext: Data
    }

    static let canPersist = SecureEnclave.isAvailable
    private static let encryptionContext = Data("Deepgram Studio API key v1".utf8)

    let directory: URL

    static func local() throws -> Self {
        let support = try FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: false
        )
        return Self(directory: support.appendingPathComponent("Deepgram Studio Credentials", isDirectory: true))
    }

    private var credentialURL: URL {
        directory.appendingPathComponent("api-key.sealed")
    }

    func read() throws -> String? {
        guard try hasPrivateDirectory() else { return nil }
        let data: Data
        do {
            data = try Data(contentsOf: credentialURL)
        } catch CocoaError.fileReadNoSuchFile {
            return nil
        }
        let record = try PropertyListDecoder().decode(SealedCredential.self, from: data)
        let privateKey = try SecureEnclave.P256.KeyAgreement.PrivateKey(
            dataRepresentation: record.wrappedPrivateKey, authenticationContext: noninteractiveContext()
        )
        var recipient = try HPKE.Recipient(
            privateKey: privateKey, ciphersuite: .P256_SHA256_AES_GCM_256,
            info: Self.encryptionContext, encapsulatedKey: record.encapsulatedKey
        )
        let plaintext = try recipient.open(record.ciphertext)
        guard let key = String(data: plaintext, encoding: .utf8), !key.isEmpty else {
            throw StudioError("The saved API key is invalid.")
        }
        return key
    }

    func save(_ key: String) throws {
        guard let accessControl = SecAccessControlCreateWithFlags(
            nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, [.privateKeyUsage], nil
        ) else {
            throw StudioError("Couldn’t create Secure Enclave protection for the API key.")
        }
        let privateKey = try SecureEnclave.P256.KeyAgreement.PrivateKey(
            accessControl: accessControl, authenticationContext: noninteractiveContext()
        )
        var sender = try HPKE.Sender(
            recipientKey: privateKey.publicKey, ciphersuite: .P256_SHA256_AES_GCM_256,
            info: Self.encryptionContext
        )
        let record = SealedCredential(
            wrappedPrivateKey: privateKey.dataRepresentation, encapsulatedKey: sender.encapsulatedKey,
            ciphertext: try sender.seal(Data(key.utf8))
        )
        let data = try PropertyListEncoder().encode(record)

        let files = FileManager.default
        try files.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard try hasPrivateDirectory() else {
            throw StudioError("Couldn’t create the local API key folder.")
        }
        let temporaryURL = directory.appendingPathComponent(UUID().uuidString)
        try data.write(to: temporaryURL, options: .withoutOverwriting)
        defer { try? files.removeItem(at: temporaryURL) }
        try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: temporaryURL.path)
        guard rename(temporaryURL.path, credentialURL.path) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    func remove() throws {
        guard try hasPrivateDirectory() else { return }
        guard unlink(credentialURL.path) == 0 || errno == ENOENT else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    private func hasPrivateDirectory() throws -> Bool {
        let attributes: [FileAttributeKey: Any]
        do {
            attributes = try FileManager.default.attributesOfItem(atPath: directory.path)
        } catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
            return false
        }
        guard attributes[.type] as? FileAttributeType == .typeDirectory,
              (attributes[.ownerAccountID] as? NSNumber)?.uint32Value == geteuid(),
              let permissions = attributes[.posixPermissions] as? NSNumber,
              permissions.uint16Value & 0o077 == 0 else {
            throw StudioError("The local API key folder must be private to your macOS user account.")
        }
        return true
    }

    private func noninteractiveContext() -> LAContext {
        let context = LAContext()
        context.interactionNotAllowed = true
        return context
    }
}

enum LegacyKeychain {
    // Called only when the user selects Import from Keychain.
    static func importKey() throws -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "local.deepgramstudio.mac",
            kSecAttrAccount as String: "deepgram-api-key",
            kSecReturnData as String: true
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else {
            throw StudioError(SecCopyErrorMessageString(status, nil) as String? ?? "Couldn’t import the API key from Keychain.")
        }
        return (result as? Data).flatMap { String(data: $0, encoding: .utf8) }
    }
}
