import Foundation
import CryptoKit

struct SavedConversation: Codable {
    let host: String
    let company: String
    let user: String
    let session: ConversationSession
    let state: ConversationState
    var presentation: PresentationState? = nil
    var link: ContinuityLink? = nil
}
struct ConversationStore {
    let directory: URL
    init(directory: URL = URL.applicationSupportDirectory.appending(path: "Conversations")) { self.directory = directory }
    private func path(host: String, company: String, user: String) -> URL {
        let digest = SHA256.hash(data: Data("\(host)|\(company)|\(user)".utf8)).map { String(format: "%02x", $0) }.joined()
        return directory.appending(path: digest + ".json")
    }
    func load(host: String, company: String, user: String) throws -> SavedConversation? {
        let url = path(host: host, company: company, user: user)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let saved = try JSONDecoder().decode(SavedConversation.self, from: Data(contentsOf: url))
        guard saved.host == host, saved.company == company, saved.user == user else { return nil }
        return saved
    }
    func save(_ saved: SavedConversation) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var resource = directory; var values = URLResourceValues(); values.isExcludedFromBackup = true
        try resource.setResourceValues(values)
        try JSONEncoder().encode(saved).write(to: path(host: saved.host, company: saved.company, user: saved.user),
                                             options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
    func remove(host: String, company: String, user: String) {
        try? FileManager.default.removeItem(at: path(host: host, company: company, user: user))
    }
    func clear() { try? FileManager.default.removeItem(at: directory) }
}
