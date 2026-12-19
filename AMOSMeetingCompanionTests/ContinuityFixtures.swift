import Foundation
@testable import AMOSMeetingCompanion

struct ContinuityHTTPReply {
    var status = 200
    var data: Data
    var delay: TimeInterval = 0
    var beforeDelivery: (@Sendable () -> Void)?
    var headers: [String: String] = [:]
}
final class ContinuityHTTPRegistry: @unchecked Sendable {
    static let shared = ContinuityHTTPRegistry()
    private let lock = NSLock()
    private var handlers: [String:(URLRequest) -> ContinuityHTTPReply] = [:]
    private var recorded: [String:[URLRequest]] = [:]
    func set(_ host: String, handler: @escaping (URLRequest) -> ContinuityHTTPReply) {
        lock.lock(); defer { lock.unlock() }; handlers[host] = handler
    }
    func remove(_ host: String) { lock.lock(); defer { lock.unlock() }; handlers[host] = nil; recorded[host] = nil }
    func requests(_ host: String) -> [URLRequest] { lock.lock(); defer { lock.unlock() }; return recorded[host] ?? [] }
    func receive(_ input: URLRequest) -> ContinuityHTTPReply {
        var request = input
        if request.httpBody == nil, let stream = request.httpBodyStream {
            stream.open(); defer { stream.close() }
            var body = Data(); var buffer = [UInt8](repeating:0,count:4096)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer,maxLength:buffer.count)
                if count <= 0 { break }; body.append(contentsOf:buffer.prefix(count))
            }
            request.httpBody = body
        }
        let host = request.url!.host!
        lock.lock(); recorded[host,default:[]].append(request); let handler = handlers[host]; lock.unlock()
        return handler?(request) ?? .init(status:500,data:Data())
    }
}
final class ContinuityTestProtocol: URLProtocol, @unchecked Sendable {
    private let lock = NSLock(); private var stopped = false
    override class func canInit(with request: URLRequest) -> Bool { request.url?.host?.hasSuffix(".continuity.test.invalid") == true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let reply = ContinuityHTTPRegistry.shared.receive(request)
        DispatchQueue.global().asyncAfter(deadline:.now()+reply.delay) { [self] in
            lock.lock(); let cancelled = stopped; lock.unlock(); guard !cancelled else { return }
            reply.beforeDelivery?()
            let response = HTTPURLResponse(url:request.url!,statusCode:reply.status,httpVersion:"HTTP/1.1",headerFields:reply.headers.merging(["Content-Type":"application/json"]) { current, _ in current })!
            client?.urlProtocol(self,didReceive:response,cacheStoragePolicy:.notAllowed)
            client?.urlProtocol(self,didLoad:reply.data); client?.urlProtocolDidFinishLoading(self)
        }
    }
    override func stopLoading() { lock.lock(); stopped = true; lock.unlock() }
}

struct ContinuityFixture {
    let host = UUID().uuidString.lowercased()+".continuity.test.invalid"
    let tenant = UUID(), user = UUID(), device = UUID(), installation = UUID()
    var url: URL { URL(string:"https://"+host)! }
    var account: WorkerAccount { .init(tenant:tenant.uuidString,user:user.uuidString) }
    var company: UUID { ContinuityIdentity.conversation("company",tenant:tenant,user:user) }
    var personal: UUID { ContinuityIdentity.conversation("personal",tenant:tenant,user:user) }
    var scope: ContinuityScope { .init(origin:url.absoluteString,tenant:tenant,user:user,conversation:company) }
    var identity: Data { json(["tenant_id":tenant.uuidString,"user_id":user.uuidString,"company_conversation_id":company.uuidString,"personal_conversation_id":personal.uuidString,"approval_installation_id":installation.uuidString]) }
    func json(_ object: Any) -> Data { try! JSONSerialization.data(withJSONObject:object,options:.sortedKeys) }
    func event(text: String? = "Keep the Tuesday draft.",kind: String = "user",id: UUID = UUID(),supersedes: UUID? = nil,target: UUID? = nil,conversation: UUID? = nil) -> ContinuityEvent {
        .init(event_id:id,conversation_id:conversation ?? company,device_id:device,topic_id:"desk",supersedes:supersedes,kind:kind,created_at:Int64(Date().timeIntervalSince1970),text:text,target:target)
    }
    func page(_ rows: [ContinuityRow],more: Bool = false) -> Data {
        struct Page: Encodable { let more: Bool; let events: [ContinuityRow] }
        return try! JSONEncoder().encode(Page(more:more,events:rows))
    }
    func client(handler: ((URLRequest) -> ContinuityHTTPReply)? = nil) -> PlatformClient {
        ContinuityHTTPRegistry.shared.set(host,handler:handler ?? { request in
            switch request.url!.path {
            case "/api/v1/continuity/identity": return .init(data:identity)
            case "/api/v1/continuity/events": return .init(data:page([]))
            case "/api/v1/worker-decisions": return .init(data:json(["decisions":[]]))
            case "/api/v1/continuity/jobs": return .init(data:json(["jobs":[]]))
            default: return .init(status:404,data:Data())
            }
        })
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [ContinuityTestProtocol.self]
        return .init(baseURL:url,transport:URLSession(configuration:config))
    }
    func decision(id: UUID = UUID(),status: String = "pending") -> WorkerDecision {
        .init(spec:.init(action_id:id,conversation_id:company,job_id:"30da90608f21",base:String(repeating:"a",count:40),
            patch_sha256:String(repeating:"b",count:64),checks:["bundle exec rspec spec/requests/tcole_spec.rb","echo café 🛰"],action:"isolated_postgres",
            expires_at:Date().addingTimeInterval(3600).timeIntervalSince1970,binding:"ae001655e853f370b90b8be6a6cfb1dfd8f2ac54c205779f8b83627620135258",device_id:device,version:1),status:status)
    }
    func decisionData(_ row: WorkerDecision) -> Data {
        var spec: [String:Any] = ["action_id":row.id.uuidString,"conversation_id":row.spec.conversation_id.uuidString,
            "job_id":row.spec.job_id,"base":row.spec.base,"patch_sha256":row.spec.patch_sha256,"checks":row.spec.checks,
            "action":row.spec.action,"expires_at":row.spec.expires_at]
        spec["binding"] = row.spec.binding; spec["device_id"] = row.spec.device_id?.uuidString; spec["version"] = row.spec.version
        return json(["spec":spec,"status":row.status])
    }
}
