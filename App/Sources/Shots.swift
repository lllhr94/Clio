import AgentKit
import Craft
import Prose
import SwiftUI
import UIKit

/// Screenshots for checking the look without a phone: CI launches Clio in the simulator with `-clioShot <screen>`
/// (the argument lands in UserDefaults), Clio fills in the demo and opens that screen, and CI takes the picture.
enum Shots {
    static var name: String? { UserDefaults.standard.string(forKey: "clioShot") }

    static var startsInChat: Bool {
        switch name {
        case "chat", "sidebar", "sidebar-past", "newchat", "plan", "model-error": true
        default: name?.hasPrefix("chat-") == true
        }
    }

    /// Scenes that need more than the opening picture: a long conversation, one jumped back to its foot, one with a
    /// reply arriving. They wait `clioShotDelay` seconds after the first frames before saying they are ready.
    static var delay: Double { UserDefaults.standard.double(forKey: "clioShotDelay") }

    enum StreamStage: String { case midway, finished }

    static var streamStage: StreamStage? {
        UserDefaults.standard.string(forKey: "clioShotStream").flatMap(StreamStage.init(rawValue:))
    }

    static var readyToken: String? { UserDefaults.standard.string(forKey: "clioShotToken") }
}

/// Draw the requested settings or workbench page directly, so CI and local device QA can inspect every screen.
struct ShotSettingsPage: View {
    let name: String
    @ObservedObject var team: TeamModel

    static let names: Set<String> = [
        "settings", "connectors", "look", "stops", "grants", "add", "pet",
        "network", "den", "roam", "study", "memory", "skills", "hosts", "routines", "vault",
        "services", "models", "capabilities", "appearance", "chat-voice", "care", "privacy",
        "care-diag", "about", "companions", "routine-hub", "search",
        "font", "tone", "voice", "context", "display", "search-engine", "notify",
        "prompts",
        "selftest", "v038-native-dark", "v038-native-light", "v038-canvas-dark", "v038-canvas-light",
        "connectors-audit", "connector-login-live", "connectors-nondcr",
        "stress-dirty", "stress-dirty-dark", "stress-dirty-large", "search-fallback",
        "service-detail", "add-service", "manage-models", "oauth-pkce", "chatgpt-oauth",
    ]

    var body: some View {
        switch name {
        case "settings": SettingsView(team: team)
        case "connectors": ConnectorsPage()
        case "look": NavigationStack { LookPage() }
        case "stops": NavigationStack { ReadingSizePage() }
        case "grants": GrantsPage(team: team)
        case "add": SetupView(team: team, onDone: {})
        case "pet": PetPage()
        case "network": NetworkSettingsPage(endpoints: team.settings.endpoints, embedded: false)
        case "den": DenPage()
        case "roam": RoamPage(browser: team.browser)
        case "study": StudyPage()
        case "memory": NavigationStack { MemoryPageV2(team: team, showsDone: true) }
        case "skills": SkillsPage(embedded: false)
        case "hosts": HillsPage(embedded: false)
        case "routines": RoutinesPage(team: team)
        case "vault": SecretsPage(embedded: false)
        case "services": NavigationStack { ServicesHubPage(team: team, openAdd: {}) }
        case "models": NavigationStack { DefaultModelsPage(team: team, openServices: {}) }
        case "capabilities": SettingsView(team: team, startAt: "capabilities")
        case "appearance": SettingsView(team: team, startAt: "appearance")
        case "chat-voice": SettingsView(team: team, startAt: "chatAndVoice")
        case "care": SettingsView(team: team, startAt: "care")
        case "privacy": SettingsView(team: team, startAt: "privacy")
        case "care-diag": CarePage(team: team, scope: .diagnostics, embedded: false)
        case "about": NavigationStack { CareAboutPage() }
        case "companions": SettingsView(team: team, startAt: "companions")
        case "routine-hub": SettingsView(team: team, startAt: "memoryAndRoutine")
        case "search": UnifiedGlobalSearchSheet(team: team, onOpenChat: { _, _ in }, onOpenMemory: {}, onOpenStudy: {})
        case "font": NavigationStack { FontPage() }
        case "tone": NavigationStack { ToneSettingsPage() }
        case "voice": NavigationStack { VoiceSettingsPage() }
        case "context": NavigationStack { ChatContextPage() }
        case "display": NavigationStack { ChatDisplayPage() }
        case "search-engine": NavigationStack { SearchSettingsPage() }
        case "notify": NavigationStack { NotificationSettingsPage() }
        case "prompts": PromptLibrarySheet(embedded: false)
        #if DEBUG
        case "selftest": DeviceSelfTestPage(team: team)
        case "v038-native-dark":
            Visual038ShowcasePage(mode: .native)
                .environment(\.colorScheme, .dark)
                .preferredColorScheme(.dark)
        case "v038-native-light":
            Visual038ShowcasePage(mode: .native)
                .environment(\.colorScheme, .light)
                .preferredColorScheme(.light)
        case "v038-canvas-dark":
            Visual038ShowcasePage(mode: .canvas)
                .environment(\.colorScheme, .dark)
                .preferredColorScheme(.dark)
        case "v038-canvas-light":
            Visual038ShowcasePage(mode: .canvas)
                .environment(\.colorScheme, .light)
                .preferredColorScheme(.light)
        case "connectors-audit": ConnectorsLiveAuditPage()
        case "connector-login-live": ConnectorLoginLiveTestPage()
        case "connectors-nondcr": ConnectorsNonDCRTestPage()
        case "stress-dirty":
            NavigationStack { StressDirtyAuditPage() }
                .environment(\.colorScheme, .light)
                .preferredColorScheme(.light)
        case "stress-dirty-dark":
            NavigationStack { StressDirtyAuditPage() }
                .environment(\.colorScheme, .dark)
                .preferredColorScheme(.dark)
        case "stress-dirty-large":
            NavigationStack { StressDirtyAuditPage() }
                .environment(\.dynamicTypeSize, .accessibility2)
        case "search-fallback":
            NavigationStack { SearchSettingsPage(previewFallbackOrder: [.tavily, .exa, .brave]) }
        case "service-detail":
            NavigationStack { ServicePage(team: team, id: team.settings.endpoints.first?.id ?? "demo-magpie") }
        case "add-service":
            AddServiceSheet(team: team, onDone: {})
        case "manage-models":
            ManageModelsSheet(team: team, id: team.settings.endpoints.first?.id ?? "demo-magpie")
        case "oauth-pkce":
            ProviderPKCEOAuthSheet(team: team, existingEndpoint: nil, onDone: {})
        case "chatgpt-oauth":
            ChatGPTOAuthSheet(team: team, existingEndpoint: nil, onDone: {})
        #endif
        default: EmptyView()
        }
    }
}

#if DEBUG
private struct DeviceSelfTestPage: View {
    struct CheckItem: Identifiable {
        let id = UUID()
        let title: String
        let passed: Bool
        let detail: String
    }

    @ObservedObject var team: TeamModel
    @State private var items: [CheckItem] = []
    @State private var finished = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Ink.Space.m) {
                HStack {
                    Text(finished ? "真机功能自检完成" : "真机功能自检运行中…")
                        .font(.system(size: Ink.Size.title, weight: .bold))
                        .foregroundStyle(Ink.ink)
                    Spacer()
                    let okCount = items.filter(\.passed).count
                    Text("\(okCount)/\(items.count)")
                        .font(Ink.mono(Ink.Size.body))
                        .foregroundStyle(okCount == items.count && finished ? Ink.ok : Ink.warn)
                }
                ForEach(items) { item in
                    HStack(alignment: .top, spacing: Ink.Space.s) {
                        Image(systemName: item.passed ? "checkmark.circle.fill" : "xmark.circle.fill")
                            .foregroundStyle(item.passed ? Ink.ok : Ink.stop)
                            .font(.system(size: Ink.Size.body))
                        VStack(alignment: .leading, spacing: Ink.Space.xs / 2) {
                            Text(item.title)
                                .font(.system(size: Ink.Size.sub, weight: .semibold))
                                .foregroundStyle(Ink.ink)
                            Text(item.detail)
                                .font(Ink.mono(Ink.Size.micro))
                                .foregroundStyle(Ink.inkSoft)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(Ink.Space.m)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .paperCard()
                }
            }
            .padding(Ink.Space.page)
        }
        .background(Ink.paper.ignoresSafeArea())
        .task { await runAll() }
    }

    private func record(_ title: String, _ passed: Bool, _ detail: String) {
        items.append(CheckItem(title: title, passed: passed, detail: detail))
    }

    private func runAll() async {
        // 1. CLIO-022 SkillSourceValidator
        let good = SkillSourceValidator.parseAndValidate(urlString: "https://github.com/apple/swift/tree/main/docs")
        let badAt = SkillSourceValidator.parseAndValidate(urlString: "https://evil.com@github.com/a/b")
        let badTrav = SkillSourceValidator.parseAndValidate(urlString: "https://github.com/a/b/tree/main/../secret")
        let badIP = SkillSourceValidator.parseAndValidate(urlString: "http://127.0.0.1/a/b")
        let skillOK: Bool
        if case .success = good, case .failure = badAt, case .failure = badTrav, case .failure = badIP {
            skillOK = true
        } else {
            skillOK = false
        }
        record("CLIO-022 Skill URL 校验", skillOK, "合法放行 / @注入、..穿越、内网IP均拦截")

        // 2. CLIO-025 BrandIcons SSRF / 内网域名拦截
        let brandOK = BrandIcons.isPublicIconDomain("https://api.openai.com/v1")
            && !BrandIcons.isPublicIconDomain("http://api.openai.com/v1")
            && !BrandIcons.isPublicIconDomain("https://localhost:8080")
            && !BrandIcons.isPublicIconDomain("https://192.168.1.50:11434")
            && !BrandIcons.isPublicIconDomain("https://nas.local/api")
            && !BrandIcons.isPublicIconDomain("https://mac.ts.net/api")
        record("CLIO-025 图标公网域名隔离", brandOK, "公网HTTPS放行 / HTTP、IP、.local、.ts.net全阻断")

        // 3. 设置搜索与深链
        let netSearch = SettingsView.searchPages(matching: "代理")
        let fontSearch = SettingsView.searchPages(matching: "文楷")
        let linkOK = SettingsPage(link: "network") == .network
            && SettingsPage(link: "proxy") == .network
            && SettingsPage(link: "dns") == .network
            && netSearch.contains(.network)
            && fontSearch.contains(.font)
        record("设置搜索与深链路由", linkOK, "代理→\(netSearch.count)项 / 文楷→\(fontSearch.count)项 / network/proxy/dns命中")

        // 4. ClioNetHub 本地双入口代理 + Keychain 存取 + 连通性诊断
        let rt = NetworkRuntime.shared
        let prev = rt.settings
        let tempProxy = ProxyProfile(
            name: "SelfTestSOCKS",
            kind: .socks5,
            host: "127.0.0.1",
            port: 19999,
            username: "tester",
            bypass: ["*.local", "10.0.0.0/8"]
        )
        rt.saveProxy(tempProxy, password: "selftest-secret-value")
        rt.update { s in
            s.routingEnabled = true
            s.defaultRoute = .proxy(tempProxy.id)
        }
        await rt.waitUntilApplied()
        let ep = rt.activeEndpoints
        let diagStart = Date()
        let diag = await rt.runDiagnostics()
        let diagElapsed = Date().timeIntervalSince(diagStart)
        let socksItem = diag.first { $0.name.contains("SOCKS5") }
        let httpItem = diag.first { $0.name.contains("HTTP") }
        let proxyItem = diag.first { $0.name.contains("SelfTestSOCKS") }
        let hubOK = ep != nil && ep!.socksPort > 0 && ep!.httpPort > 0
            && socksItem?.status == .ok && httpItem?.status == .ok
            && proxyItem?.status == .fail && (proxyItem?.elapsedMs ?? 99_999) < 2000
        let diagSummary = diag.map { "\($0.name):\($0.status.rawValue)(\($0.elapsedMs)ms)" }.joined(separator: " | ")
        rt.deleteProxy(id: tempProxy.id)
        rt.update { $0 = prev }
        await rt.waitUntilApplied()
        record(
            "ClioNetHub 本地双入口与快速失败",
            hubOK,
            String(format: "ports=%@ total=%.2fs | %@", ep.map { "\($0.socksPort)/\($0.httpPort)" } ?? "nil", diagElapsed, diagSummary)
        )

        // 5. Den (iSH ARM64 Alpine) 真机启动 + 统一环境变量 + /etc/clio-net 挂载
        let woke = await Den.shared.wake()
        if woke {
            let envRes = await Den.shared.run(
                "uname -m && printf 'ENV:%s|%s|%s\\n' \"$OPENSSL_armcap\" \"$GODEBUG\" \"$TZ\" && ls -d /etc/clio-net /etc/ssh/ssh_config.d/90-clio-net.conf 2>&1",
                timeout: 15,
                shown: false
            )
            let out = envRes.output.trimmingCharacters(in: .whitespacesAndNewlines)
            let envOK = envRes.code == 0 && out.contains("ENV:0|asyncpreemptoff=1|") && out.contains("/etc/clio-net")
            record("Alpine 内核启动与环境挂载", envOK, out.replacingOccurrences(of: "\n", with: " ; "))

            // 6. killpg 整组强杀测试（子进程 sleep 30 必须在超时后迅速结束）
            let t0 = Date()
            let killRes = await Den.shared.run("sh -c 'sleep 30 & wait'", timeout: 1.2, shown: false)
            let dt = Date().timeIntervalSince(t0)
            let killOK = killRes.timedOut && dt < 5.0
            record("内核 killpg 整组强杀", killOK, String(format: "timedOut=%@ elapsed=%.2fs", "\(killRes.timedOut)", dt))

            // 7. 256 KB 无换行流防 OOM 上限测试
            let bigRes = await Den.shared.run("head -c 300000 /dev/zero | tr '\\0' 'a'", timeout: 15, shown: false)
            let bigOK = bigRes.code == 0 && bigRes.output.count >= 250_000
            record("256KB 无换行流防 OOM", bigOK, "code=\(bigRes.code) chars=\(bigRes.output.count)")
        } else {
            record("Alpine 内核启动与环境挂载", false, "wake() 返回 false: \(Den.shared.state)")
        }

        // 8. CLIO-039 BackupCrypto v2 流式分块加解密与防篡改
        do {
            let chunkSize = 4_096
            let sample = Data((0..<(chunkSize * 2 + 512)).map { UInt8($0 % 251) })
            var cipher = Data()
            let enc = try BackupCrypto.StreamEncryptor(passphrase: "selftest-v2", chunkSize: chunkSize) { cipher.append($0) }
            try enc.append(sample)
            try enc.finish()
            let plain = try BackupCrypto.decrypt(cipher, passphrase: "selftest-v2")
            var tampered = cipher
            tampered[tampered.count - 1] ^= 0x01
            let rejected: Bool
            do {
                _ = try BackupCrypto.decrypt(tampered, passphrase: "selftest-v2")
                rejected = false
            } catch {
                rejected = true
            }
            let ok = BackupCrypto.isEncrypted(cipher) && plain == sample && rejected
            record("CLIO-039 流式分块加密 v2", ok, "plain=\(sample.count)B cipher=\(cipher.count)B tamperRejected=\(rejected)")
        } catch {
            record("CLIO-039 流式分块加密 v2", false, error.localizedDescription)
        }

        // 9. SQLiteEngine WAL + 事务回滚 + 损坏隔离
        do {
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("selftest-sql-\(UUID().uuidString)", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: tmp) }
            let dbURL = tmp.appendingPathComponent("probe.db")
            let conn = try SQLiteConnection.open(at: dbURL, options: SQLiteOpenOptions(excludeFromBackup: true))
            let mode = try conn.pragmaString("journal_mode").lowercased()
            let busy = try conn.pragmaInt32("busy_timeout")
            conn.close()
            try Data("broken-header".utf8).write(to: dbURL)
            let moved = SQLiteConnection.quarantineCorruptDatabase(at: dbURL)
            let ok = mode == "wal" && busy == 5_000 && moved != nil && !FileManager.default.fileExists(atPath: dbURL.path)
            record("SQLiteEngine WAL 与损坏隔离", ok, "mode=\(mode) busy=\(busy)ms quarantined=\(moved != nil)")
        } catch {
            record("SQLiteEngine WAL 与损坏隔离", false, error.localizedDescription)
        }

        // 10. 0.38 ArchiveReader ZIP + 路径穿越阻断
        do {
            let goodZip = Self.makeTinyZip(entries: [
                ("docs/readme.txt", Data("Clio 0.38 压缩包真机测试".utf8)),
            ])
            let evilZip = Self.makeTinyZip(entries: [
                ("../evil.txt", Data("blocked".utf8)),
            ])
            let listing = try ArchiveReader.list(data: goodZip, fileName: "demo.zip")
            let entries = listing.entries
            let textData = try ArchiveReader.readEntry("docs/readme.txt", in: goodZip, fileName: "demo.zip")
            let text = String(data: textData, encoding: .utf8) ?? ""
            var blocked = false
            do {
                _ = try ArchiveReader.list(data: evilZip, fileName: "evil.zip")
            } catch {
                blocked = true
            }
            let ok = entries.contains(where: { $0.path == "docs/readme.txt" }) && text == "Clio 0.38 压缩包真机测试" && blocked
            record("0.38 ArchiveReader 压缩包与穿越拦截", ok, "entries=\(entries.count) readOK=\(text.count)字 traversalBlocked=\(blocked)")
        } catch {
            record("0.38 ArchiveReader 压缩包与穿越拦截", false, error.localizedDescription)
        }

        // 11. 0.38 DocumentExtractor 多编码与奇数字节 BOM 拦截
        do {
            let utf16 = "UTF-16 中文测试".data(using: .utf16) ?? Data()
            let dec16 = DocumentExtractor.extract(data: utf16, fileName: "u16.txt")
            let rtf = Data("{\\rtf1\\ansi Hello \\u20013?\\u25991?}".utf8)
            let decRtf = DocumentExtractor.extract(data: rtf, fileName: "a.rtf")
            let oddBin = DocumentExtractor.decodeText(Data([0xFF, 0xFE, 0x00]))
            let ok = dec16?.encodingName == "UTF-16" && dec16?.text == "UTF-16 中文测试"
                && decRtf?.kind == .rtf && (decRtf?.text.contains("中文") == true)
                && oddBin == nil
            record("0.38 DocumentExtractor 解码与二进制拦截", ok, "utf16=\(dec16?.encodingName ?? "nil") rtf=\(decRtf?.kind.rawValue ?? "nil") oddBinNil=\(oddBin == nil)")
        }

        // 12. 0.38 内置离线 Mermaid v11.4.1 引擎资源
        do {
            let hasMermaid = PreparedPreview.hasBundledMermaidJS()
            let url = Bundle.main.url(forResource: "mermaid.min", withExtension: "js")
            let sizeKB = ((try? url?.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) / 1024
            record("0.38 离线 Mermaid 引擎随包校验", hasMermaid && sizeKB > 500, "loaded=\(hasMermaid) size=\(sizeKB)KB")
        }

        // 13. 0.38 VisualSpec + TableSemanticHighlighter + ExtraBodySanitizer
        do {
            let kpi = InlineVisualDetector.classify(language: "clio-visual", text: #"{"type":"kpi","items":[{"label":"营收","value":"203.77亿","delta":"-9.81%","tone":"negative"}]}"#, closed: true)
            let toneUp = TableSemanticHighlighter.tone(for: "强利好")
            let toneDown = TableSemanticHighlighter.tone(for: "偏利空")
            let clean = ExtraBodySanitizer.sanitize(["model": .string("evil"), "seed": .number(42), "messages": .array([])]).accepted
            let isKPI: Bool
            if case .native(let spec, _) = kpi, spec.normalizedType == "kpi" { isKPI = true } else { isKPI = false }
            let ok = isKPI && toneUp == .positive && toneDown == .negative && clean["model"] == nil && clean["messages"] == nil && clean["seed"]?.int == 42
            record("0.38 可视化解析与 ExtraBody 保护", ok, "kpi=\(isKPI) semantic=\(toneUp != nil && toneDown != nil) sanitizedKeys=\(clean.keys.sorted().joined(separator: ","))")
        }

        // 14. 0.38 层二离线画布真机快照（SVG + Mermaid）
        do {
            let theme = CardStyleKit.Theme.current(dark: true)
            let svgSnap = await InteractiveThumbnails.shared.inlineSnapshot(
                for: InlineVisualSource(kind: .svg, source: #"<svg viewBox="0 0 200 80" xmlns="http://www.w3.org/2000/svg"><rect x="4" y="4" width="192" height="72" rx="12" fill="var(--raised)" stroke="var(--accent)"/></svg>"#),
                width: 340,
                theme: theme
            )
            let svgDiag = InteractiveThumbnails.shared.lastInlineDiagnostic
            let mmdSnap = await InteractiveThumbnails.shared.inlineSnapshot(
                for: InlineVisualSource(kind: .mermaid, source: "flowchart LR\n  A[输入] --> B[渲染]"),
                width: 340,
                theme: theme
            )
            let mmdDiag = InteractiveThumbnails.shared.lastInlineDiagnostic
            let ok = svgSnap != nil && mmdSnap != nil
            record("0.38 层二离线画布真机出图", ok, "svg=\(svgDiag) mermaid=\(mmdDiag)")
        }

        finished = true
    }

    private static func makeTinyZip(entries: [(String, Data)]) -> Data {
        func appendLE16(_ d: inout Data, _ v: UInt16) {
            d.append(UInt8(v & 0xFF)); d.append(UInt8((v >> 8) & 0xFF))
        }
        func appendLE32(_ d: inout Data, _ v: UInt32) {
            d.append(UInt8(v & 0xFF)); d.append(UInt8((v >> 8) & 0xFF))
            d.append(UInt8((v >> 16) & 0xFF)); d.append(UInt8((v >> 24) & 0xFF))
        }
        var out = Data()
        var central = Data()
        for (name, payload) in entries {
            let nameData = Data(name.utf8)
            let offset = UInt32(out.count)
            appendLE32(&out, 0x04034B50); appendLE16(&out, 20); appendLE16(&out, 0); appendLE16(&out, 0)
            appendLE16(&out, 0); appendLE16(&out, 0); appendLE32(&out, 0)
            appendLE32(&out, UInt32(payload.count)); appendLE32(&out, UInt32(payload.count))
            appendLE16(&out, UInt16(nameData.count)); appendLE16(&out, 0)
            out.append(nameData); out.append(payload)

            appendLE32(&central, 0x02014B50); appendLE16(&central, 20); appendLE16(&central, 20)
            appendLE16(&central, 0); appendLE16(&central, 0); appendLE16(&central, 0); appendLE16(&central, 0)
            appendLE32(&central, 0); appendLE32(&central, UInt32(payload.count)); appendLE32(&central, UInt32(payload.count))
            appendLE16(&central, UInt16(nameData.count)); appendLE16(&central, 0); appendLE16(&central, 0)
            appendLE16(&central, 0); appendLE16(&central, 0); appendLE32(&central, 0); appendLE32(&central, offset)
            central.append(nameData)
        }
        let cdOffset = UInt32(out.count)
        out.append(central)
        appendLE32(&out, 0x06054B50); appendLE16(&out, 0); appendLE16(&out, 0)
        appendLE16(&out, UInt16(entries.count)); appendLE16(&out, UInt16(entries.count))
        appendLE32(&out, UInt32(central.count)); appendLE32(&out, cdOffset); appendLE16(&out, 0)
        return out
    }
}

private struct Visual038ShowcasePage: View {
    enum Mode { case native, canvas }
    let mode: Mode

    @State private var deepSeekChoice: ThinkingSelection = .effort("high")
    @State private var claudeChoice: ThinkingSelection = .effort("medium")

    private static let kpiSource = """
    {"type":"kpi","items":[{"label":"前三季度营收","value":"203.77 亿","delta":"同比 -9.81%","tone":"negative"},{"label":"三季度末在手订单","value":"38.22 亿","delta":"同比 +72.64%","tone":"positive"}],"source":"同花顺财经"}
    """
    private static let chartSource = """
    {"type":"chart","chartKind":"line","title":"2026年在手订单变化（亿元）","unit":"亿元","series":[{"name":"在手订单","points":[{"x":"一季度末","y":22.1},{"x":"二季度末","y":29.4},{"x":"三季度末","y":38.22}]}],"footnote":"今年以来在手订单持续增长。","source":"新浪财经"}
    """
    private static let heatmapSource = """
    {"type":"heatmap","title":"五家公司综合评分","columns":["业绩","订单","题材","估值","修复"],"rows":[{"label":"亚翔集成","scores":[5,4,4,5,3]},{"label":"柏诚股份","scores":[2,5,5,2,5]},{"label":"圣晖集成","scores":[4,4,5,4,4]},{"label":"至纯科技","scores":[1,4,5,1,4]}],"footnote":"主观研究评分，满分 5 分。"}
    """
    private static let treeSource = """
    {"type":"tree","root":{"title":"太极实业","subtitle":"无锡国资背景","bullets":[],"children":[{"title":"十一科技","bullets":["晶圆厂设计","工程总承包","洁净室建设"],"tag":"半导体扩产逻辑","tone":"positive"},{"title":"海太半导体","bullets":["SK 海力士合作","存储芯片封装","存储芯片测试"],"tag":"存储封测逻辑","tone":"positive"}]}}
    """
    private static let mermaidSource = """
    flowchart LR
      A[存储涨价] --> B[晶圆厂扩产]
      B --> C[洁净室建设]
      B --> D[国产半导体设备]
      C --> E[订单加速落地]
      D --> E
    """
    private static let svgSource = """
    <svg viewBox="0 0 320 120" xmlns="http://www.w3.org/2000/svg">
      <rect x="8" y="16" width="90" height="88" rx="14" fill="var(--raised)" stroke="var(--accent)" stroke-width="1.5"/>
      <text x="53" y="54" text-anchor="middle" fill="var(--ink)" font-size="13" font-weight="600">层一原生</text>
      <text x="53" y="76" text-anchor="middle" fill="var(--ink-soft)" font-size="11">120Hz 图表</text>
      <path d="M104 60 L132 60" stroke="var(--rule)" stroke-width="2" marker-end="url(#arr)"/>
      <rect x="136" y="16" width="176" height="88" rx="14" fill="var(--raised)" stroke="var(--accent)" stroke-width="1.5"/>
      <text x="224" y="54" text-anchor="middle" fill="var(--ink)" font-size="13" font-weight="600">层二离线画布</text>
      <text x="224" y="76" text-anchor="middle" fill="var(--ink-soft)" font-size="11">SVG · HTML · Mermaid</text>
    </svg>
    """

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Ink.Space.l) {
                if mode == .native {
                    Text("0.38 思考拉条 & 层一原生可视化")
                        .font(.system(size: Ink.Size.title, weight: .bold))
                        .foregroundStyle(Ink.ink)

                    ThinkingEffortSlider(
                        model: ThinkingSliderModel(
                            offeredSelections: [.inheritDefault, .explicitOff, .effort("low"), .effort("high"), .effort("max")],
                            savedSelection: deepSeekChoice
                        ),
                        modelLabel: "DeepSeek V4.1 Flash",
                        onSelect: { deepSeekChoice = $0 }
                    )

                    ThinkingEffortSlider(
                        model: ThinkingSliderModel(
                            offeredSelections: [.inheritDefault, .effort("minimal"), .effort("low"), .effort("medium"), .effort("high"), .effort("xhigh")],
                            savedSelection: .effort("medium")
                        ),
                        modelLabel: "自定义中转 · 全档位示例",
                        compact: true,
                        canProbeDisable: true,
                        onSelect: { _ in },
                        onProbeDisable: {}
                    )

                    if let p = InlineVisualDetector.classify(language: "clio-visual", text: Self.kpiSource, closed: true) {
                        InlineVisualCardView(payload: p, containerWidth: 360)
                    }
                    if let p = InlineVisualDetector.classify(language: "clio-visual", text: Self.chartSource, closed: true) {
                        InlineVisualCardView(payload: p, containerWidth: 360)
                    }
                    if let p = InlineVisualDetector.classify(language: "clio-visual", text: Self.heatmapSource, closed: true) {
                        InlineVisualCardView(payload: p, containerWidth: 360)
                    }
                    if let p = InlineVisualDetector.classify(language: "clio-visual", text: Self.treeSource, closed: true) {
                        InlineVisualCardView(payload: p, containerWidth: 360)
                    }
                } else {
                    Text("0.38 层二离线画布（Mermaid & SVG）")
                        .font(.system(size: Ink.Size.title, weight: .bold))
                        .foregroundStyle(Ink.ink)

                    InlineVisualCardView(payload: .canvas(.mermaid, source: Self.mermaidSource), containerWidth: 360)
                    InlineVisualCardView(payload: .canvas(.svg, source: Self.svgSource), containerWidth: 360)

                    ThinkingEffortSlider(
                        model: ThinkingSliderModel(
                            offeredSelections: [.inheritDefault, .explicitOff, .effort("low"), .effort("medium"), .effort("high"), .effort("max")],
                            savedSelection: claudeChoice
                        ),
                        modelLabel: "Claude Sonnet 4.6",
                        compact: true,
                        onSelect: { claudeChoice = $0 }
                    )
                }
            }
            .padding(Ink.Space.page)
        }
        .background(Ink.paper.ignoresSafeArea())
    }
}

private struct ConnectorsLiveAuditPage: View {
    struct Row: Identifiable {
        let id: String
        let name: String
        let ok: Bool
        let detail: String
    }

    @State private var rows: [Row] = []
    @State private var diagNote = "检测网络 DNS 与代理状态中…"
    @State private var done = false

    private static let targets: [(String, String, String)] = [
        ("rube", "Composio", "https://connect.composio.dev/mcp"),
        ("vercel", "Vercel", "https://mcp.vercel.com"),
        ("airtable", "Airtable", "https://mcp.airtable.com/mcp"),
        ("atlassian", "Atlassian", "https://mcp.atlassian.com/v1/mcp"),
        ("notion", "Notion", "https://mcp.notion.com/mcp"),
        ("linear", "Linear", "https://mcp.linear.app/mcp"),
        ("monday", "Monday", "https://mcp.monday.com/mcp"),
        ("stripe", "Stripe", "https://mcp.stripe.com"),
        ("netlify", "Netlify", "https://netlify-mcp.netlify.app/mcp"),
        ("neon", "Neon", "https://mcp.neon.tech/mcp"),
        ("sentry", "Sentry", "https://mcp.sentry.dev/mcp"),
        ("supabase", "Supabase", "https://mcp.supabase.com/mcp"),
        ("cloudflare", "Cloudflare", "https://bindings.mcp.cloudflare.com/mcp"),
        ("canva", "Canva", "https://mcp.canva.com/mcp"),
        ("exa", "Exa(免登录)", "https://mcp.exa.ai/mcp"),
        ("deepwiki", "DeepWiki(免登录)", "https://mcp.deepwiki.com/mcp"),
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Ink.Space.xs) {
                HStack {
                    Text(done ? "真机连接器登录实测完成" : "真机连接器登录实测中…")
                        .font(.system(size: Ink.Size.title, weight: .bold))
                        .foregroundStyle(Ink.ink)
                    Spacer()
                    let okCount = rows.filter(\.ok).count
                    Text("\(okCount)/\(rows.count)")
                        .font(Ink.mono(Ink.Size.body))
                        .foregroundStyle(okCount == Self.targets.count && done ? Ink.ok : Ink.warn)
                }

                Text(diagNote)
                    .font(Ink.mono(Ink.Size.micro))
                    .foregroundStyle(Ink.inkSoft)
                    .padding(Ink.Space.s)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .paperCard()

                ForEach(rows) { item in
                    HStack(spacing: Ink.Space.s) {
                        Image(systemName: item.ok ? "checkmark.circle.fill" : "xmark.circle.fill")
                            .foregroundStyle(item.ok ? Ink.ok : Ink.stop)
                            .font(.system(size: Ink.Size.small))
                        Text(item.name)
                            .font(.system(size: Ink.Size.small, weight: .semibold))
                            .foregroundStyle(Ink.ink)
                        Spacer(minLength: Ink.Space.xs)
                        Text(item.detail)
                            .font(Ink.mono(Ink.Size.micro))
                            .foregroundStyle(item.ok ? Ink.inkSoft : Ink.stop)
                            .lineLimit(2)
                            .multilineTextAlignment(.trailing)
                    }
                    .padding(.horizontal, Ink.Space.m)
                    .padding(.vertical, 6)
                    .paperCard()
                }
            }
            .padding(.horizontal, Ink.Space.page)
            .padding(.vertical, Ink.Space.m)
        }
        .background(Ink.paper.ignoresSafeArea())
        .task {
            let sampleURL = URL(string: "https://mcp.notion.com/mcp")!
            let wasFakeIP = PrivateNetworkPolicy.shared.fakeIPCompatEnabled
            let kinds = await Task.detached(priority: .utility) {
                LocalAddress.resolveAddressKinds("mcp.notion.com")
            }.value
            let defaultEval = await URLAccessPurpose.oauthEndpoint.evaluate(sampleURL)
            let kindList = kinds.map(\.rawValue).joined(separator: ",")
            let diagName = defaultEval.diagnostic?.rawValue ?? "ok"
            diagNote = "fakeIP默认=\(wasFakeIP) dns=[\(kindList)] eval=\(diagName)"
            if !defaultEval.allowed && kinds.contains(.fakeIPRange) && !wasFakeIP {
                PrivateNetworkPolicy.shared.fakeIPCompatEnabled = true
                diagNote += " → 实测临时开启Fake-IP兼容"
            }
            defer {
                if PrivateNetworkPolicy.shared.fakeIPCompatEnabled != wasFakeIP {
                    PrivateNetworkPolicy.shared.fakeIPCompatEnabled = wasFakeIP
                }
            }
            let results = await withTaskGroup(of: (Int, Row).self) { group in
                for (idx, item) in Self.targets.enumerated() {
                    group.addTask {
                        let r = await MCPAuth.probeLoginReadiness(url: item.2)
                        return (idx, Row(id: item.0, name: item.1, ok: r.ok, detail: r.detail))
                    }
                }
                var collected: [(Int, Row)] = []
                for await pair in group { collected.append(pair) }
                return collected.sorted { $0.0 < $1.0 }.map(\.1)
            }
            rows = results
            done = true
        }
    }
}

private struct ConnectorLoginLiveTestPage: View {
    @State private var status = "即将执行真实「用 Notion 登录」全链路…"
    @State private var started = false
    private let notion = Connector.catalogByID["notion"]!

    var body: some View {
        NavigationStack {
            ConnectorDetail(connector: notion)
                .safeAreaInset(edge: .bottom) {
                    Text(status)
                        .font(Ink.mono(Ink.Size.micro))
                        .foregroundStyle(Ink.ink)
                        .padding(Ink.Space.s)
                        .frame(maxWidth: .infinity)
                        .background(Ink.paperRaised)
                }
        }
        .onAppear {
            guard !started else { return }
            started = true
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(600))
                let wasFakeIP = PrivateNetworkPolicy.shared.fakeIPCompatEnabled
                PrivateNetworkPolicy.shared.fakeIPCompatEnabled = true
                defer { PrivateNetworkPolicy.shared.fakeIPCompatEnabled = wasFakeIP }
                status = "正在调用 ConnectorWork.connect(notion)…"
                let err = await ConnectorWork.shared.connect(notion, token: nil, options: MCPLoginOptions())
                status = err ?? "连接成功"
            }
        }
    }
}

private struct ConnectorsNonDCRTestPage: View {
    struct Row: Identifiable {
        let id: String
        let name: String
        let detail: String
    }

    @State private var rows: [Row] = []
    @State private var done = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Ink.Space.s) {
                Text(done ? "非 DCR 与 Fake-IP 报错实测完成" : "实测中…")
                    .font(.system(size: Ink.Size.title, weight: .bold))
                    .foregroundStyle(Ink.ink)
                ForEach(rows) { item in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.name)
                            .font(.system(size: Ink.Size.sub, weight: .semibold))
                            .foregroundStyle(Ink.ink)
                        Text(item.detail)
                            .font(.system(size: Ink.Size.small))
                            .foregroundStyle(Ink.stop)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(Ink.Space.m)
                    .paperCard()
                }
            }
            .padding(Ink.Space.page)
        }
        .background(Ink.paper.ignoresSafeArea())
        .task {
            let wasFakeIP = PrivateNetworkPolicy.shared.fakeIPCompatEnabled
            defer { PrivateNetworkPolicy.shared.fakeIPCompatEnabled = wasFakeIP }
            var out: [Row] = []

            // 1. Test Notion with fakeIPCompat OFF (what user hits if they haven't enabled it)
            PrivateNetworkPolicy.shared.fakeIPCompatEnabled = false
            if let notion = Connector.catalogByID["notion"] {
                let err = await ConnectorWork.shared.connect(notion, token: nil, options: MCPLoginOptions())
                out.append(Row(id: "notion-nofakeip", name: "Notion（未开 Fake-IP 兼容）", detail: err ?? "成功"))
            }

            // 2. Test the 4 non-DCR / allowlist providers with fakeIPCompat ON
            PrivateNetworkPolicy.shared.fakeIPCompatEnabled = true
            for id in ["github", "asana", "box", "figma"] {
                guard let c = Connector.catalogByID[id] else { continue }
                let err = await ConnectorWork.shared.connect(c, token: nil, options: MCPLoginOptions())
                out.append(Row(id: id, name: "\(c.name)（直接点登录）", detail: err ?? "成功"))
            }
            rows = out
            done = true
        }
    }
}

/// Worst-case UI stress harness inspired by Emil Kowalski's `break-ui` catalog and Impeccable's native audit:
/// validates long diacritic/ZWJ/CJK names, unbreakable URLs/filenames, extreme counters, eased fade edges,
/// and stacked progress/undo toast pills across Light, Dark, and Accessibility Large Text modes.
private struct StressDirtyAuditPage: View {
    @State private var chosenStop = 2

    private let stressStops: [Stop<Int>] = [
        Stop(value: 0, name: "极简", detail: "0 字"),
        Stop(value: 1, name: "适中", detail: "1,284 字"),
        Stop(value: 2, name: "Benachrichtigungseinstellungen", detail: "999,999+"),
        Stop(value: 3, name: "超长档位（含多语言与括号说明）", detail: "12,345,678.90"),
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Ink.Space.l) {
                RowCard(title: "极端人名 / Emoji / 音标") {
                    RowLabel(
                        "person.crop.circle",
                        tint: Ink.Tile.accent,
                        title: "Aleksandra Wiśniewska-Kowalczyk",
                        hint: "连字符+重音",
                        line: "Đặng Thị Ngọc Hân · Seán O'Brien-Ó Súilleabháin",
                        end: .valueChevron("999+", Ink.accent)
                    )
                    RowLabel(
                        "sparkles",
                        tint: Ink.Tile.xiang,
                        title: "👩🏽‍💻 陆知行-Clio超长旅伴名测试展示不裁切",
                        line: "J · 王秀英 · 🦊 Fox · Paramètres de confidentialité et de sécurité",
                        end: .dotValueChevron(Ink.ok, "1,284", Ink.inkSoft)
                    )
                }

                RowCard(title: "不可折行标识 / 长文件名 / 档位控件") {
                    RowLabel(
                        "link",
                        tint: Ink.Tile.dai,
                        title: "https://api.northwind-industries-holdings.example.test/v1/models/claude-sonnet-4-6-extended-thinking",
                        line: "bartholomew.fitzgerald+billing-notifications@northwind-industries-holdings.example.com",
                        end: .chevron
                    )
                    RowLabel(
                        "doc.text",
                        tint: Ink.Tile.zhu,
                        title: "Q3 Board Deck — FINAL (revised) v12 [approved by legal].pdf",
                        line: "IMG_20250914_183022_HDR_portrait_edited_edited.HEIC",
                        end: .value("48.6 MB", Ink.inkSoft)
                    )
                    StopRow(
                        title: "极端档位控件压测",
                        value: $chosenStop,
                        stops: stressStops,
                        line: "点开检查大字号与超长标签下的垂直胶囊布局",
                        defaultValue: 1
                    )
                    .padding(.horizontal, Ink.Space.l)
                    .padding(.vertical, Ink.Space.s)
                }

                VStack(alignment: .leading, spacing: Ink.Space.s) {
                    SectionTitle("等宽数字 & 缓动溢出渐隐")
                    VStack(alignment: .leading, spacing: Ink.Space.m) {
                        HStack(spacing: Ink.Space.m) {
                            metricTile(label: "零态", value: "0")
                            metricTile(label: "单数", value: "1")
                            metricTile(label: "大额", value: "12,345,678.90")
                        }
                        ScrollView(.horizontal, showsIndicators: false) {
                            Text("curl -H 'Authorization: Bearer <redacted>' https://api.northwind-industries-holdings.example.test/v1/responses?stream=true&max_tokens=16384")
                                .font(Ink.mono(Ink.Size.small))
                                .foregroundStyle(Ink.ink)
                                .padding(.horizontal, Ink.Space.m)
                                .padding(.vertical, Ink.Space.s)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        .background(Ink.paper, in: RoundedRectangle(cornerRadius: Ink.Radius.small, style: .continuous))
                        .overlay(alignment: .trailing) {
                            Ink.easedFadeGradient(
                                color: Ink.paper,
                                from: 0,
                                to: 1,
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                            .frame(width: Ink.Space.xl)
                            .allowsHitTesting(false)
                        }
                        .clipShape(RoundedRectangle(cornerRadius: Ink.Radius.small, style: .continuous))
                    }
                    .padding(Ink.Space.l)
                    .paperCard()
                }
            }
            .padding(.horizontal, Ink.Space.page)
            .padding(.vertical, Ink.Space.l)
        }
        .background(Ink.paper.ignoresSafeArea())
        .navigationTitle("UI 脏数据压测")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            ToastCenter.shared.showProgress("正在压缩上下文…", dedupeKey: "stress-dirty-progress")
            ToastCenter.shared.show(
                "已删除「Benachrichtigungseinstellungen」",
                symbol: "trash",
                tint: Ink.inkSoft,
                actionTitle: L.t("actions.undo"),
                dedupeKey: "stress-dirty-undo",
                duration: 20
            ) {}
        }
    }

    private func metricTile(label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: Ink.Space.xs / 2) {
            Text(label)
                .font(.system(size: Ink.Size.micro))
                .foregroundStyle(Ink.inkFaint)
                .lineLimit(1)
            Text(value)
                .font(.system(size: Ink.Size.sub, weight: .semibold).monospacedDigit())
                .foregroundStyle(Ink.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(Ink.Space.s)
        .background(Ink.paper, in: RoundedRectangle(cornerRadius: Ink.Radius.small, style: .continuous))
    }
}
#endif

/// Signal the simulator after the screen has a window and had two opportunities to draw.
struct ShotReady: UIViewRepresentable {
    let token: String

    func makeUIView(context: Context) -> Probe { Probe(token: token) }
    func updateUIView(_ view: Probe, context: Context) {}

    final class Probe: UIView {
        private let token: String
        private var displayLink: CADisplayLink?
        private var frames = 0

        init(token: String) {
            self.token = token
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            displayLink?.invalidate()
            displayLink = nil
            guard window != nil, frames < 2 else { return }
            let link = CADisplayLink(target: self, selector: #selector(didRefresh))
            displayLink = link
            link.add(to: .main, forMode: .common)
        }

        @objc private func didRefresh() {
            guard bounds.width > 0, bounds.height > 0 else { return }
            frames += 1
            guard frames == 2 else { return }
            displayLink?.invalidate()
            displayLink = nil
            let token = token
            DispatchQueue.main.asyncAfter(deadline: .now() + max(0, Shots.delay)) {
                let marker = FileManager.default.temporaryDirectory.appendingPathComponent("clio-shot-ready")
                try? token.write(to: marker, atomically: true, encoding: .utf8)
            }
        }
    }
}
