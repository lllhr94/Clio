import Craft
import Foundation
import SwiftUI

enum ServicePigment {
    private static let cycle: [Color] = [
        Ink.Tile.dai,
        Ink.Tile.xiang,
        Ink.Tile.zhu,
        Ink.Tile.teng,
        Ink.Tile.yan,
        Ink.Tile.mo,
    ]

    static func spineColor(for endpoint: Endpoint) -> Color {
        if let serviceID = Service.of(endpoint)?.id {
            switch serviceID {
            case "magpie": return Ink.Tile.dai
            case "claude": return Ink.Tile.xiang
            case "deepseek": return Ink.Tile.teng
            case "kimi", "kimi-code": return Ink.Tile.mo
            case "glm", "zhipu-coding": return Ink.Tile.dai
            case "minimax", "minimax-coding": return Ink.Tile.yan
            case "siliconflow", "opencode-go": return Ink.Tile.zhu
            case "openai": return Ink.Tile.mo
            case "gemini": return Ink.Tile.dai
            default: break
            }
        }
        let hash = endpoint.id.unicodeScalars.reduce(0) { $0 &+ Int($1.value) }
        return cycle[abs(hash) % cycle.count]
    }
}

struct ServicesHubPage: View {
    @ObservedObject var team: TeamModel
    let openAdd: () -> Void

    @State private var pauseRevision = 0
    @State private var oauthRevision = 0

    private var activeEndpoints: [Endpoint] {
        let _ = pauseRevision
        return team.settings.endpoints.filter { !ServiceExtras.isPaused($0.id) }
    }

    private var pausedEndpoints: [Endpoint] {
        let _ = pauseRevision
        return team.settings.endpoints.filter { ServiceExtras.isPaused($0.id) }
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Ink.Space.m) {
                masthead
                if team.phase == .demo {
                    Text(L.t("settings.demoData"))
                        .font(Ink.footnote)
                        .foregroundStyle(Ink.inkSoft)
                        .padding(.horizontal, Ink.Space.xs)
                }
                if team.settings.endpoints.isEmpty {
                    emptyCard
                } else {
                    deskPenCard
                    ForEach(activeEndpoints) { endpoint in
                        activeCard(endpoint)
                    }
                    if !pausedEndpoints.isEmpty {
                        SectionTitle(L.t("services.paused"))
                            .padding(.top, Ink.Space.s)
                        ForEach(pausedEndpoints) { endpoint in
                            pausedCard(endpoint)
                        }
                    }
                }
                Text(L.t("settings.keyStorageNote"))
                    .font(Ink.footnote)
                    .foregroundStyle(Ink.inkFaint)
                    .padding(.horizontal, Ink.Space.xs)
                    .padding(.top, Ink.Space.xs)
            }
            .padding(.horizontal, Ink.Space.page)
            .padding(.vertical, Ink.Space.l)
        }
        .scrollEdgeEffectStyle(.soft, for: .vertical)
        .background(Ink.paper.ignoresSafeArea())
        .navigationTitle("")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Haptics.light()
                    openAdd()
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel(L.t("settings.addService"))
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: ProviderOAuthStore.didChangeNotification)) { _ in
            oauthRevision &+= 1
        }
        .onReceive(NotificationCenter.default.publisher(for: ServiceExtras.didChangeNotification)) { _ in
            pauseRevision &+= 1
        }
    }

    private var masthead: some View {
        let total = team.settings.endpoints.count
        let activeCount = activeEndpoints.count
        return VStack(spacing: Ink.Space.xs) {
            HStack(alignment: .lastTextBaseline, spacing: Ink.Space.s) {
                Text(L.t("settings.modelService"))
                    .font(Ink.mark(Ink.Size.title, bold: true))
                    .foregroundStyle(Ink.ink)
                if let hint = L.hint("settings.modelService") {
                    Text(hint)
                        .font(.system(size: Ink.Size.small))
                        .foregroundStyle(Ink.inkFaint)
                }
                Spacer(minLength: Ink.Space.s)
                Text(L.format("services.activeCountSummary", activeCount, total))
                    .font(Ink.mono(Ink.Size.small, weight: .medium))
                    .foregroundStyle(Ink.inkSoft)
            }
            .padding(.horizontal, Ink.Space.xs)
            .padding(.bottom, Ink.Space.xs)

            VStack(spacing: 2) {
                Rectangle().fill(Ink.rule).frame(height: 1)
                Rectangle().fill(Ink.rule.opacity(0.6)).frame(height: 0.5)
            }
        }
        .padding(.bottom, Ink.Space.xs)
    }

    private var emptyCard: some View {
        Button(action: openAdd) {
            RowLabel("plus", tint: Ink.Tile.dai, title: L.t("settings.addService"))
        }
        .buttonStyle(PressStyle())
        .paperCard()
    }

    @ViewBuilder
    private var deskPenCard: some View {
        let _ = pauseRevision
        if let resolved = team.resolveActive(team.settings.defaultModel) {
            NavigationLink {
                ServicePage(team: team, id: resolved.endpoint.id)
            } label: {
                HStack(spacing: Ink.Space.m) {
                    Capsule(style: .continuous)
                        .fill(Ink.accent)
                        .frame(width: 3.5 * UIScale.factor)
                        .padding(.vertical, Ink.Space.xs)
                    VStack(alignment: .leading, spacing: Ink.Space.xs) {
                        HStack(spacing: Ink.Space.xs) {
                            Image(systemName: "pencil.line")
                                .font(.system(size: Ink.Size.micro, weight: .semibold))
                            Text(L.t("services.currentDefaultModel"))
                                .font(.system(size: Ink.Size.micro, weight: .semibold))
                            Spacer(minLength: 0)
                            Kit.chevron
                        }
                        .foregroundStyle(Ink.accent)

                        Text(resolved.endpoint.distinguishableDisplayName(for: resolved.model))
                            .font(Ink.mono(Ink.Size.body, weight: .semibold))
                            .foregroundStyle(Ink.ink)
                            .lineLimit(1)

                        HStack(spacing: Ink.Space.s) {
                            Circle()
                                .fill(Ink.ok)
                                .frame(width: 6 * UIScale.factor, height: 6 * UIScale.factor)
                            Text(resolved.endpoint.name)
                                .font(.system(size: Ink.Size.small))
                                .foregroundStyle(Ink.inkSoft)
                                .lineLimit(1)
                            Text(resolved.endpoint.kind.shortProtocolTitle)
                                .font(.system(size: Ink.Size.micro))
                                .foregroundStyle(Ink.inkFaint)
                                .lineLimit(1)
                        }
                    }
                }
                .padding(.vertical, Ink.Space.m)
                .padding(.leading, Ink.Space.s)
                .padding(.trailing, Ink.Space.l)
                .frame(maxWidth: .infinity, alignment: .leading)
                .paperCard()
                .contentShape(Rectangle())
            }
            .buttonStyle(PressStyle())
        }
    }

    private func activeCard(_ endpoint: Endpoint) -> some View {
        let _ = oauthRevision
        let oauthMeta = ProviderOAuthStore.meta(for: endpoint.id)
        let previewModels = endpoint.models.prefix(2).map { endpoint.distinguishableDisplayName(for: $0) }.joined(separator: ", ")
        let hasMore = endpoint.models.count > 2

        return VStack(spacing: 0) {
            HStack(spacing: Ink.Space.m) {
                Capsule(style: .continuous)
                    .fill(ServicePigment.spineColor(for: endpoint))
                    .frame(width: 3 * UIScale.factor)
                    .padding(.vertical, Ink.Space.xs)

                VStack(alignment: .leading, spacing: Ink.Space.s) {
                    NavigationLink {
                        ServicePage(team: team, id: endpoint.id)
                    } label: {
                        HStack(alignment: .center, spacing: Ink.Space.m) {
                            ServiceIcon(service: Service.of(endpoint), size: 38 * UIScale.factor, name: endpoint.name)
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: Ink.Space.xs / 2) {
                                Text(endpoint.name)
                                    .font(Ink.serif(Ink.Size.body, bold: true))
                                    .foregroundStyle(Ink.ink)
                                    .lineLimit(1)
                                HStack(spacing: Ink.Space.xs) {
                                    Text(endpoint.kind.shortProtocolTitle)
                                        .font(.system(size: Ink.Size.micro))
                                        .foregroundStyle(Ink.inkFaint)
                                    if let oauthMeta {
                                        Text(oauthMeta.needsReauth ? L.t("services.oauthReauthNeeded") : (oauthMeta.accountLabel ?? L.t("services.oauthSignedInTag")))
                                            .font(.system(size: Ink.Size.micro, weight: .medium))
                                            .foregroundStyle(oauthMeta.needsReauth ? Ink.warn : Ink.accent)
                                            .lineLimit(1)
                                    }
                                }
                            }
                            Spacer(minLength: Ink.Space.xs)
                            trailingLedger(endpoint, oauthMeta: oauthMeta)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    DashedHairline()

                    HStack(spacing: Ink.Space.s) {
                        NavigationLink {
                            ServicePage(team: team, id: endpoint.id)
                        } label: {
                            HStack(spacing: Ink.Space.xs) {
                                if endpoint.models.isEmpty {
                                    Text(L.t("services.noActiveModels"))
                                        .font(.system(size: Ink.Size.micro))
                                        .foregroundStyle(Ink.warn)
                                } else {
                                    Text(L.format("services.activeModelsCount", endpoint.models.count))
                                        .font(.system(size: Ink.Size.micro, weight: .medium))
                                        .foregroundStyle(Ink.inkSoft)
                                    Text(hasMore ? "\(previewModels)…" : previewModels)
                                        .font(Ink.mono(Ink.Size.micro))
                                        .foregroundStyle(Ink.inkFaint)
                                        .lineLimit(1)
                                }
                                Spacer(minLength: 0)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        Toggle("", isOn: pauseBinding(for: endpoint.id, isActive: true))
                            .labelsHidden()
                            .tint(Ink.accent)
                            .scaleEffect(0.84, anchor: .trailing)
                            .accessibilityLabel(L.t("services.pauseService"))
                    }
                }
            }
            .padding(.vertical, Ink.Space.m)
            .padding(.leading, Ink.Space.s)
            .padding(.trailing, Ink.Space.l)
        }
        .paperCard()
    }

    @ViewBuilder
    private func trailingLedger(_ endpoint: Endpoint, oauthMeta: ProviderOAuthMeta?) -> some View {
        if Balance.source(baseURL: endpoint.baseURL) != nil && team.phase != .demo && endpoint.isActiveProtocol {
            ServiceBalanceLine(team: team, endpoint: endpoint, compactLedger: true)
        } else if let oauthMeta, oauthMeta.needsReauth {
            HStack(spacing: Ink.Space.xs / 2) {
                Circle().fill(Ink.warn).frame(width: 6 * UIScale.factor, height: 6 * UIScale.factor)
                Text(L.t("services.oauthReauthorize"))
                    .font(.system(size: Ink.Size.micro, weight: .semibold))
                    .foregroundStyle(Ink.warn)
            }
        } else {
            VStack(alignment: .trailing, spacing: 1) {
                HStack(spacing: Ink.Space.xs / 2) {
                    Circle()
                        .fill(endpoint.isActiveProtocol ? Ink.ok : Ink.stop)
                        .frame(width: 6 * UIScale.factor, height: 6 * UIScale.factor)
                    Text(endpoint.isActiveProtocol ? L.t("services.gatewayOnline") : L.t("services.inactive"))
                        .font(.system(size: Ink.Size.micro, weight: .medium))
                        .foregroundStyle(endpoint.isActiveProtocol ? Ink.ok : Ink.stop)
                }
                if let port = URL(string: endpoint.baseURL)?.port {
                    Text(verbatim: ":\(port)")
                        .font(Ink.mono(Ink.Size.micro))
                        .foregroundStyle(Ink.inkFaint)
                }
            }
        }
    }

    private func pausedCard(_ endpoint: Endpoint) -> some View {
        HStack(spacing: Ink.Space.m) {
            NavigationLink {
                ServicePage(team: team, id: endpoint.id)
            } label: {
                HStack(spacing: Ink.Space.m) {
                    ServiceIcon(service: Service.of(endpoint), size: 32 * UIScale.factor, name: endpoint.name)
                        .opacity(0.75)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: Ink.Space.xs / 2) {
                        Text(endpoint.name)
                            .font(Ink.serif(Ink.Size.sub, bold: true))
                            .foregroundStyle(Ink.inkSoft)
                            .lineLimit(1)
                        Text(L.format("services.pausedHiddenModels", endpoint.models.count))
                            .font(.system(size: Ink.Size.micro))
                            .foregroundStyle(Ink.inkFaint)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Toggle("", isOn: pauseBinding(for: endpoint.id, isActive: false))
                .labelsHidden()
                .tint(Ink.accent)
                .scaleEffect(0.84, anchor: .trailing)
                .accessibilityLabel(L.t("services.pauseService"))
        }
        .padding(.horizontal, Ink.Space.l)
        .padding(.vertical, Ink.Space.m)
        .background(Ink.surfaceSubtle.opacity(0.58), in: RoundedRectangle(cornerRadius: Ink.Radius.card, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Ink.Radius.card, style: .continuous)
                .strokeBorder(Ink.rule, style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
        )
    }

    private func pauseBinding(for id: String, isActive: Bool) -> Binding<Bool> {
        Binding(
            get: { isActive },
            set: { nextActive in
                Haptics.tick(0.45)
                withAnimation(Ink.Motion.settle) {
                    ServiceExtras.setPaused(!nextActive, for: id)
                    pauseRevision &+= 1
                }
            }
        )
    }
}

struct DashedHairline: View {
    var body: some View {
        GeometryReader { geo in
            Path { path in
                path.move(to: CGPoint(x: 0, y: 0.5))
                path.addLine(to: CGPoint(x: geo.size.width, y: 0.5))
            }
            .stroke(Ink.rule.opacity(0.8), style: StrokeStyle(lineWidth: 0.5, dash: [3, 3]))
        }
        .frame(height: 1)
    }
}

struct ServiceArchiveHeader: View {
    let endpoint: Endpoint
    @AppStorage private var paused: Bool

    init(endpoint: Endpoint) {
        self.endpoint = endpoint
        _paused = AppStorage(wrappedValue: false, ServiceExtras.pauseKey(endpoint.id))
    }

    var body: some View {
        HStack(alignment: .center, spacing: Ink.Space.m) {
            ServiceIcon(service: Service.of(endpoint), size: 40 * UIScale.factor, name: endpoint.name)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Ink.Space.xs) {
                Text(endpoint.name)
                    .font(Ink.serif(Ink.Size.title, bold: true))
                    .foregroundStyle(Ink.ink)
                HStack(spacing: Ink.Space.s) {
                    Circle()
                        .fill(statusColor)
                        .frame(width: Ink.Space.s, height: Ink.Space.s)
                        .accessibilityLabel(statusText)
                    ServiceStamp(title: endpoint.kind.displayTitle)
                    if paused { ServiceStamp(title: L.t("services.paused"), tint: Ink.warn) }
                }
            }
        }
    }

    private var statusColor: Color {
        if !endpoint.isActiveProtocol { return Ink.stop }
        if paused || endpoint.models.isEmpty { return Ink.warn }
        return Ink.ok
    }

    private var statusText: String {
        if !endpoint.isActiveProtocol { return L.t("services.inactive") }
        if paused { return L.t("services.paused") }
        return L.t(endpoint.models.isEmpty ? "services.noActiveModels" : "services.active")
    }
}

struct ServiceStamp: View {
    let title: String
    var tint: Color = Ink.inkSoft

    var body: some View {
        Text(title)
            .font(.system(size: Ink.Size.micro, weight: .medium))
            .foregroundStyle(tint)
            .lineLimit(1)
            .padding(.horizontal, Ink.Space.s)
            .padding(.vertical, Ink.Space.xs)
            .background(Ink.mine, in: Capsule(style: .continuous))
    }
}

struct ServiceBalanceLine: View {
    @ObservedObject var team: TeamModel
    let endpoint: Endpoint
    var showsDashboard = false
    var compactLedger = false
    private static var session: URLSession { NetworkRuntime.shared.session(for: .default, ephemeral: true) }
    @State private var reading: Balance.Reading?
    @State private var failed = false

    private var source: Balance.Source? { Balance.source(baseURL: endpoint.baseURL) }
    private var dashboard: URL? { Balance.dashboard(baseURL: endpoint.baseURL) }
    private var canLoad: Bool { team.phase != .demo && endpoint.isActiveProtocol && source != nil }

    var body: some View {
        if canLoad || (showsDashboard && dashboard != nil && team.phase != .demo) {
            Group {
                if compactLedger {
                    compactBody
                } else {
                    fullBody
                }
            }
            .task(id: endpoint.recipientIdentity) {
                reading = nil
                failed = false
                guard canLoad, let source else { return }
                do {
                    let value = try await read(source)
                    if !Task.isCancelled { reading = value }
                } catch {
                    if !Task.isCancelled { failed = true }
                }
            }
        }
    }

    private var compactBody: some View {
        VStack(alignment: .trailing, spacing: 1) {
            if let reading {
                Text(reading.shown)
                    .font(Ink.serif(Ink.Size.body, bold: true))
                    .foregroundStyle(Ink.ink)
                    .monospacedDigit()
                    .lineLimit(1)
                Text(L.t(reading.symbol == "%" ? "services.quotaRemaining" : "settings.balance"))
                    .font(.system(size: Ink.Size.micro))
                    .foregroundStyle(Ink.inkFaint)
            } else if !failed {
                ProgressView()
                    .controlSize(.mini)
            }
        }
    }

    private var fullBody: some View {
        HStack(alignment: .center, spacing: Ink.Space.m) {
            if canLoad {
                VStack(alignment: .leading, spacing: Ink.Space.xs / 2) {
                    if let reading {
                        Text(reading.shown)
                            .font(Ink.serif(Ink.Size.title, bold: true))
                            .foregroundStyle(Ink.ink)
                            .monospacedDigit()
                        Text(reading.detail ?? L.t(reading.symbol == "%" ? "services.quotaRemaining" : "settings.balance"))
                            .font(.system(size: Ink.Size.micro))
                            .foregroundStyle(Ink.inkFaint)
                    } else {
                        Text(L.t(failed ? "services.balanceUnavailable" : "services.balanceLoading"))
                            .font(.system(size: Ink.Size.micro))
                            .foregroundStyle(Ink.inkFaint)
                    }
                }
            }
            if showsDashboard, let dashboard {
                Spacer(minLength: 0)
                Link(destination: dashboard) {
                    HStack(spacing: Ink.Space.xs / 2) {
                        Text(L.t("services.accountDashboard"))
                        Image(systemName: "arrow.up.right")
                    }
                    .font(.system(size: Ink.Size.micro, weight: .semibold))
                    .foregroundStyle(Ink.accent)
                }
            }
        }
    }

    private func read(_ source: Balance.Source) async throws -> Balance.Reading {
        guard let key = await team.readAPIKey(for: endpoint), !key.isEmpty,
              team.settings.endpoints.contains(where: { $0.id == endpoint.id && $0.recipientIdentity == endpoint.recipientIdentity }) else {
            throw URLError(.userAuthenticationRequired)
        }
        try Task.checkCancellation()
        var request = URLRequest(url: source.url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.httpShouldHandleCookies = false
        request.setValue(source.authorizationValue(for: key), forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await Self.session.data(for: request, delegate: OAuthRedirectGuard())
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let balance = Balance.parse(String(decoding: data, as: UTF8.self), baseURL: endpoint.baseURL) else {
            throw URLError(.cannotParseResponse)
        }
        return balance
    }
}
