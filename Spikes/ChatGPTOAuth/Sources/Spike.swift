#if DEBUG || CLIO_OAUTH_STANDALONE
import SwiftUI
import SafariServices

struct OAuthBrowserPage: Identifiable { let id = UUID(); let url: URL }
struct OAuthRegistration: Codable {
    var requestedPlan = false
    var client: String?
    var subject: String?
    var credentials: OAuthCredentials?
}

@MainActor final class OAuthSpike: ObservableObject {
    @Published var page: OAuthBrowserPage?
    @Published var status = ""
    @Published var busy = false
    @Published var catalog: [OAuthContract.Model] = []
    @Published var model = ""
    @Published var prompt = "请分三行介绍月球。"
    @Published var output = ""
    @Published private(set) var account = OAuthRegistration()
    private var loop: OAuthLoopback?
    private var timer: Task<Void, Never>?
    private var generation = UUID()
    init() {
        do {
            if let data = try OAuthKeyStore.read("registration") {
                account = try JSONDecoder().decode(OAuthRegistration.self, from: data)
            }
        } catch { status = error.localizedDescription; busy = true }
    }
    private func persist(_ value: OAuthRegistration) throws {
        try OAuthKeyStore.save("registration", JSONEncoder().encode(value))
        account = value
    }
    private func close() {
        generation = UUID()
        timer?.cancel()
        loop?.stop()
        loop = nil
        page = nil
    }
    func cancel() { close(); busy = false; status = "已取消" }
    func authorize(plan: Bool = false, probe: Bool = false) {
        guard !busy, !plan || account.credentials != nil else { return }
        busy = true
        status = "正在等待本机回调"
        do {
            let attempt = try OAuthAttempt()
            let host = try OAuthKeyStore.host()
            let listener = try OAuthLoopback()
            loop = listener
            let id = generation
            let selected = account
            var redirect = ""
            timer = Task {
                try? await Task.sleep(for: .seconds(600))
                guard !Task.isCancelled, generation == id else { return }
                cancel(); status = "授权已超时"
            }
            listener.start { [weak self] uri in
                guard let self, self.generation == id else { return }
                redirect = uri
                if probe {
                    page = OAuthBrowserPage(url: URL(string: uri + "?state=" + attempt.state + "&code=probe&client_id=probe")!)
                    return
                }
                var fields = ["client_id": selected.client ?? OAuthContract.initial, "ext_agent_host_id": host,
                              "resource": OAuthContract.resource, "response_type": "code", "redirect_uri": uri,
                              "state": attempt.state, "nonce": attempt.nonce, "code_challenge": attempt.challenge,
                              "code_challenge_method": "S256", "scope": OAuthContract.identity]
                if selected.client == nil { fields["agent_name_hint"] = "Clio" }
                if plan {
                    fields["scope"] = OAuthContract.identity + " offline_access resource.invoke " + OAuthContract.direct
                    fields["prompt"] = "consent"
                }
                fields["id_token_hint"] = selected.credentials?.idToken
                page = OAuthBrowserPage(url: URL(string: OAuthContract.issuer + "/api/accounts/authorize?" + OAuthContract.form(fields))!)
            } receive: { [weak self] target in
                guard let self, self.generation == id else { return }
                close()
                do {
                    guard Date() < attempt.expires else { throw OAuthFailure("授权已超时") }
                    let result = try OAuthContract.callback(target: target, state: attempt.state, registered: probe ? nil : selected.client)
                    if probe { busy = false; status = "本机 Safari 回调成功"; return }
                    run {
                        let grant = try await OAuthAPI.token(["grant_type": "authorization_code", "code": result.code,
                            "client_id": result.client, "resource": OAuthContract.resource, "redirect_uri": redirect, "code_verifier": attempt.verifier])
                        guard let jwt = grant.id_token else { throw OAuthFailure("缺少身份令牌") }
                        let keys = try await OAuthAPI.fetch(OAuthAPI.request(OAuthContract.issuer + "/.well-known/jwks.json"))
                        let sub = try verifiedSubject(jwt, keys: keys, client: result.client, nonce: attempt.nonce)
                        guard selected.subject == nil || sub == selected.subject else { throw OAuthFailure("账号不匹配") }
                        let c = OAuthCredentials(client: result.client, subject: sub, idToken: jwt, access: grant.access_token,
                            scope: grant.scope ?? "", refresh: grant.refresh_token, expires: Date().addingTimeInterval(Double(grant.expires_in)))
                        try self.persist(OAuthRegistration(requestedPlan: plan, client: result.client, subject: sub, credentials: c))
                        if plan {
                            self.status = c.permitsPlan ? "套餐授权成功" : "已登录，本次未授予套餐权限"
                        } else { self.status = "已登录" }
                    }
                } catch { busy = false; status = error.localizedDescription }
            } failed: { [weak self] in
                guard let self, self.generation == id else { return }
                cancel(); status = "本机监听失败"
            }
        } catch { close(); busy = false; status = error.localizedDescription }
    }
    private func run(_ work: @escaping @MainActor () async throws -> Void) {
        busy = true
        Task {
            defer { busy = false }
            do { try await work() } catch { status = error.localizedDescription }
        }
    }
    private func authorized() async throws -> OAuthCredentials {
        guard account.requestedPlan, var c = account.credentials, c.permitsPlan else { throw OAuthFailure("需要授权使用套餐") }
        if c.expires.timeIntervalSinceNow < 60 {
            guard let refresh = c.refresh else { throw OAuthFailure("请重新授权套餐") }
            let grant = try await OAuthAPI.token(["grant_type": "refresh_token", "resource": OAuthContract.resource,
                                              "client_id": c.client, "refresh_token": refresh])
            c = OAuthCredentials(client: c.client, subject: c.subject, idToken: c.idToken, access: grant.access_token,
                            scope: grant.scope ?? c.scope, refresh: grant.refresh_token ?? refresh,
                            expires: Date().addingTimeInterval(Double(grant.expires_in)))
            try persist(OAuthRegistration(requestedPlan: true, client: c.client, subject: c.subject, credentials: c))
        }
        guard c.permitsPlan else { throw OAuthFailure("套餐权限未获批准") }
        return c
    }
    func models() {
        guard !busy else { return }
        catalog = []; model = ""; status = "正在获取模型"
        run {
            let c = try await self.authorized()
            let data = try await OAuthAPI.fetch(OAuthAPI.request(OAuthContract.resource + "/models", access: c.access))
            self.catalog = try JSONDecoder().decode(OAuthContract.Catalog.self, from: data).visible
            self.model = self.catalog.first?.slug ?? ""
            self.status = self.catalog.isEmpty ? "账号没有可选模型" : "模型已更新"
        }
    }
    func send() {
        guard !busy, catalog.contains(where: { $0.slug == model }), !prompt.isEmpty else { return }
        output = ""; status = "正在接收"
        run {
            let c = try await self.authorized()
            try await OAuthAPI.stream(c, model: self.model, text: self.prompt) { self.output += $0 }
            self.status = "回复完成"
        }
    }
    func disconnect() {
        guard !busy, let c = account.credentials else { return }
        run {
            var revoked = true
            do { try await OAuthAPI.revoke(c) } catch { revoked = false }
            try self.persist(OAuthRegistration(client: c.client, subject: c.subject, credentials: nil))
            self.catalog = []; self.model = ""; self.output = ""
            self.status = revoked ? "已断开" : "本机已断开，远端撤销未确认。可在 ChatGPT 设置中断开。"
        }
    }
}

struct OAuthSafariPage: UIViewControllerRepresentable {
    let url: URL
    let cancel: () -> Void
    final class Coordinator: NSObject, SFSafariViewControllerDelegate {
        let cancel: () -> Void
        init(_ cancel: @escaping () -> Void) { self.cancel = cancel }
        func safariViewControllerDidFinish(_ controller: SFSafariViewController) { cancel() }
    }
    func makeCoordinator() -> Coordinator { Coordinator(cancel) }
    func makeUIViewController(context: Context) -> SFSafariViewController {
        let browser = SFSafariViewController(url: url)
        browser.delegate = context.coordinator
        return browser
    }
    func updateUIViewController(_ uiViewController: SFSafariViewController, context: Context) {}
}

#if CLIO_OAUTH_STANDALONE
@main struct ClioOAuthApp: App {
    var body: some Scene { WindowGroup { ClioOAuthPage() } }
}
#endif

struct ClioOAuthPage: View {
    @StateObject private var spike = OAuthSpike()
    var body: some View {
            NavigationStack {
                Form {
                    Button("测试本机 Safari 回调") { spike.authorize(probe: true) }
                    if spike.account.credentials == nil {
                        Button("使用 ChatGPT 登录") { spike.authorize() }
                    } else {
                        Text("已登录 · " + String((spike.account.subject ?? "").suffix(8)))
                        Button("授权使用 ChatGPT 套餐") { spike.authorize(plan: true) }
                        Button("断开连接") { spike.disconnect() }
                    }
                    if spike.account.requestedPlan && spike.account.credentials?.permitsPlan == true {
                        Button("获取可用模型") { spike.models() }
                        if !spike.catalog.isEmpty {
                            Picker("模型", selection: $spike.model) {
                                ForEach(spike.catalog, id: \.slug) { Text($0.display_name).tag($0.slug) }
                            }
                            TextField("消息", text: $spike.prompt)
                            Button("发送一次") { spike.send() }.disabled(spike.prompt.isEmpty)
                        }
                    }
                    Text(spike.status)
                    if !spike.output.isEmpty { Text(spike.output).textSelection(.enabled) }
                }
                .disabled(spike.busy)
                .navigationTitle("Clio OAuth")
                .sheet(item: $spike.page) { page in
                    OAuthSafariPage(url: page.url) { if spike.page?.id == page.id { spike.cancel() } }
                        .interactiveDismissDisabled()
                }
            }
    }
}
#endif
