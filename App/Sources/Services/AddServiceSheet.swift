import AgentKit
import SwiftUI

struct AddServiceSheet: View {
    @ObservedObject var team: TeamModel
    let onDone: () -> Void

    @State private var category: Service.Category = .recommended
    @State private var search = ""
    @State private var detent: PresentationDetent = .large
    @State private var destination: SetupRoute?
    @State private var magpieKind: Endpoint.Kind = .openaiResponses
    @State private var showingChatGPT = false
    @State private var showingPKCE = false

    private struct SetupRoute: Identifiable, Hashable {
        let id: String
        let kind: Endpoint.Kind?
    }

    private var cleanSearch: String {
        search.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private var showsFeaturedMagpie: Bool {
        guard Service.byID["magpie"] != nil else { return false }
        if cleanSearch.isEmpty { return true }
        return "magpie 喜鹊 网关 3425 gateway".contains(cleanSearch)
            || cleanSearch.contains("magpie")
            || cleanSearch.contains("喜鹊")
    }

    private var showsChatGPTCard: Bool {
        if cleanSearch.isEmpty { return true }
        return "chatgpt openai plus pro 订阅 套餐 oauth 登录".contains(cleanSearch)
            || cleanSearch.contains("chatgpt")
            || cleanSearch.contains("openai")
            || cleanSearch.contains("plus")
    }

    private var showsPKCECard: Bool {
        if cleanSearch.isEmpty { return true }
        return "oauth pkce 登录 账号 浏览器 回调".contains(cleanSearch)
            || cleanSearch.contains("oauth")
            || cleanSearch.contains("pkce")
    }

    private var filteredPresets: [Service] {
        let pool: [Service]
        if cleanSearch.isEmpty {
            pool = Service.catalog.filter { $0.category == category && $0.id != "magpie" && !$0.oauthOnly }
        } else {
            pool = Service.catalog.filter { item in
                guard item.id != "magpie", !item.oauthOnly else { return false }
                return item.name.lowercased().contains(cleanSearch)
                    || item.note.lowercased().contains(cleanSearch)
                    || item.id.lowercased().contains(cleanSearch)
                    || item.kind.displayTitle.lowercased().contains(cleanSearch)
            }
        }
        return pool
    }

    private let gridColumns = [
        GridItem(.flexible(), spacing: Ink.Space.s),
        GridItem(.flexible(), spacing: Ink.Space.s),
    ]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Ink.Space.m) {
                    if showsFeaturedMagpie, let magpie = Service.byID["magpie"] {
                        magpieGatewayCard(magpie)
                    }
                    if showsChatGPTCard {
                        chatgptOAuthCard
                    }
                    if showsPKCECard {
                        oauthPKCECard
                    }
                    if cleanSearch.isEmpty {
                        SlidingCapsuleControl(selection: $category, options: Service.Category.allCases, compact: true) { item in
                            L.t(item.titleKey)
                        }
                    } else {
                        SectionTitle("\(L.t("settings.addService")) · \(filteredPresets.count)")
                    }
                    presetGrid
                }
                .padding(.horizontal, Ink.Space.page)
                .padding(.vertical, Ink.Space.l)
            }
            .scrollDismissesKeyboard(.interactively)
            .scrollEdgeEffectStyle(.soft, for: .vertical)
            .background(Ink.paper.ignoresSafeArea())
            .navigationTitle(L.t("settings.addService"))
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: L.t("services.searchProvidersPrompt"))
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button(L.t("actions.cancel")) {
                        Haptics.light()
                        onDone()
                    }
                }
            }
            .navigationDestination(item: $destination) { route in
                if let service = Service.byID[route.id] {
                    SetupView(team: team, preset: service, initialKind: route.kind, onDone: onDone)
                        .navigationTitle(service.name)
                        .navigationBarTitleDisplayMode(.inline)
                }
            }
            .sheet(isPresented: $showingChatGPT) {
                ChatGPTOAuthSheet(team: team, existingEndpoint: nil, onDone: onDone)
            }
            .sheet(isPresented: $showingPKCE) {
                ProviderPKCEOAuthSheet(team: team, existingEndpoint: nil, onDone: onDone)
            }
        }
        .detentPaperBackdrop(detent: $detent)
    }

    private func magpieGatewayCard(_ magpie: Service) -> some View {
        HStack(spacing: Ink.Space.m) {
            Capsule(style: .continuous)
                .fill(Ink.Tile.dai)
                .frame(width: 3.5 * UIScale.factor)
                .padding(.vertical, Ink.Space.xs)

            VStack(alignment: .leading, spacing: Ink.Space.m) {
                HStack(spacing: Ink.Space.m) {
                    ServiceIcon(service: magpie, size: Kit.badge)
                    VStack(alignment: .leading, spacing: Ink.Space.xs / 2) {
                        Text(magpie.name)
                            .font(Ink.serif(Ink.Size.body, bold: true))
                            .foregroundStyle(Ink.ink)
                            .lineLimit(1)
                        Text(L.t("services.magpieSubtitle"))
                            .font(.system(size: Ink.Size.micro))
                            .foregroundStyle(Ink.inkSoft)
                            .lineLimit(1)
                    }
                    Spacer(minLength: Ink.Space.xs)
                    Button {
                        Haptics.light()
                        detent = .large
                        destination = SetupRoute(id: magpie.id, kind: magpieKind)
                    } label: {
                        Text(L.t("services.connectAction"))
                            .font(.system(size: Ink.Size.small, weight: .semibold))
                            .foregroundStyle(Ink.accent)
                            .padding(.horizontal, Ink.Space.m)
                            .frame(height: 30 * UIScale.factor)
                            .background(Ink.accentWash, in: Capsule())
                    }
                    .buttonStyle(PressStyle(haptic: false))
                }

                SlidingCapsuleControl(
                    selection: $magpieKind,
                    options: Endpoint.Kind.selectableKinds,
                    compact: true
                ) { kind in
                    kind.shortProtocolTitle
                }

                HStack(spacing: Ink.Space.xs) {
                    Text(":3425")
                        .foregroundStyle(Ink.inkSoft)
                    Text("→")
                        .foregroundStyle(Ink.inkFaint)
                    Text(magpieKind.defaultRoutePath)
                        .foregroundStyle(Ink.accent)
                    Spacer(minLength: 0)
                    Text(L.t("services.magpiePortHint"))
                        .font(.system(size: Ink.Size.micro))
                        .foregroundStyle(Ink.inkFaint)
                        .lineLimit(1)
                }
                .font(Ink.mono(Ink.Size.micro))
            }
        }
        .padding(.vertical, Ink.Space.m)
        .padding(.leading, Ink.Space.s)
        .padding(.trailing, Ink.Space.l)
        .paperCard()
    }

    private var chatgptOAuthCard: some View {
        Button {
            Haptics.light()
            showingChatGPT = true
        } label: {
            HStack(spacing: Ink.Space.m) {
                Capsule(style: .continuous)
                    .fill(Ink.ok)
                    .frame(width: 3.5 * UIScale.factor)
                    .padding(.vertical, Ink.Space.xs)
                if let chatgpt = Service.byID["chatgpt"] {
                    ServiceIcon(service: chatgpt, size: Kit.badge)
                } else {
                    IconBadge(symbol: "sparkles", tint: Ink.Tile.accent)
                }
                VStack(alignment: .leading, spacing: Ink.Space.xs / 2) {
                    Text(L.t("services.chatgptTitle"))
                        .font(.system(size: Ink.Size.sub, weight: .semibold))
                        .foregroundStyle(Ink.ink)
                        .lineLimit(1)
                    Text(L.t("services.chatgptSubtitle"))
                        .font(.system(size: Ink.Size.micro))
                        .foregroundStyle(Ink.inkSoft)
                        .lineLimit(1)
                }
                Spacer(minLength: Ink.Space.xs)
                Kit.chevron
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

    private var oauthPKCECard: some View {
        Button {
            Haptics.light()
            showingPKCE = true
        } label: {
            HStack(spacing: Ink.Space.m) {
                Capsule(style: .continuous)
                    .fill(Ink.accent)
                    .frame(width: 3.5 * UIScale.factor)
                    .padding(.vertical, Ink.Space.xs)
                IconBadge(symbol: "person.badge.key", tint: Ink.Tile.accent)
                VStack(alignment: .leading, spacing: Ink.Space.xs / 2) {
                    Text(L.t("services.oauthPKCETitle"))
                        .font(.system(size: Ink.Size.sub, weight: .semibold))
                        .foregroundStyle(Ink.ink)
                        .lineLimit(1)
                    Text(L.t("services.oauthPKCESubtitle"))
                        .font(.system(size: Ink.Size.micro))
                        .foregroundStyle(Ink.inkSoft)
                        .lineLimit(1)
                }
                Spacer(minLength: Ink.Space.xs)
                Kit.chevron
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

    @ViewBuilder
    private var presetGrid: some View {
        let items = filteredPresets
        if items.isEmpty {
            Text(L.t("services.searchNoPresets"))
                .font(Ink.footnote)
                .foregroundStyle(Ink.inkFaint)
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(Ink.Space.xl)
                .background(Ink.surfaceSubtle.opacity(0.55), in: RoundedRectangle(cornerRadius: Ink.Radius.card, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: Ink.Radius.card, style: .continuous)
                        .strokeBorder(Ink.rule, style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
                )
        } else {
            LazyVGrid(columns: gridColumns, spacing: Ink.Space.s) {
                ForEach(items) { service in
                    presetTile(service)
                }
            }
        }
    }

    private func presetTile(_ service: Service) -> some View {
        Button {
            Haptics.light()
            detent = .large
            destination = SetupRoute(id: service.id, kind: nil)
        } label: {
            VStack(alignment: .leading, spacing: Ink.Space.s) {
                HStack(alignment: .top) {
                    ServiceIcon(service: service, size: 32 * UIScale.factor)
                    Spacer(minLength: Ink.Space.xs)
                    Text(service.kind.shortProtocolTitle)
                        .font(Ink.mono(Ink.Size.micro))
                        .foregroundStyle(Ink.inkFaint)
                        .lineLimit(1)
                }
                VStack(alignment: .leading, spacing: Ink.Space.xs / 2) {
                    Text(service.name)
                        .font(Ink.serif(Ink.Size.sub, bold: true))
                        .foregroundStyle(Ink.ink)
                        .lineLimit(1)
                    Text(service.note)
                        .font(.system(size: Ink.Size.micro))
                        .foregroundStyle(Ink.inkSoft)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
            }
            .padding(Ink.Space.m)
            .frame(maxWidth: .infinity, minHeight: 106 * UIScale.factor, alignment: .topLeading)
            .paperCard()
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle(haptic: false))
    }
}

private extension Service.Category {
    var titleKey: String {
        switch self {
        case .recommended: return "services.recommended"
        case .codingPlan: return "services.codingPlans"
        case .customAndLocal: return "services.customAndLocal"
        }
    }
}
