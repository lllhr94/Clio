import AgentKit
import Craft
import SwiftUI

enum ModelFamilyCatalog {
    struct Group: Identifiable {
        let id: String
        let number: String
        let title: String
        let tint: Color
        let models: [String]
    }

    private struct Definition {
        let id: String
        let title: String
        let tint: Color
        let matches: (String) -> Bool
    }

    private static let definitions: [Definition] = [
        Definition(id: "openai", title: "GPT / Codex", tint: Ink.Tile.mo) { lower in
            lower.contains("gpt") || lower.contains("codex") || lower.contains("openai")
                || lower.hasPrefix("o1") || lower.hasPrefix("o3") || lower.hasPrefix("o4")
                || lower.contains("/o1") || lower.contains("/o3") || lower.contains("/o4")
        },
        Definition(id: "claude", title: "Claude", tint: Ink.Tile.xiang) { lower in
            lower.contains("claude") || lower.contains("anthropic")
        },
        Definition(id: "gemini", title: "Gemini", tint: Ink.Tile.dai) { lower in
            lower.contains("gemini") || lower.contains("gemma")
        },
        Definition(id: "deepseek", title: "DeepSeek", tint: Ink.Tile.teng) { lower in
            lower.contains("deepseek")
        },
        Definition(id: "qwen", title: "Qwen", tint: Ink.Tile.zhu) { lower in
            lower.contains("qwen") || lower.contains("qwq") || lower.contains("qvq")
        },
        Definition(id: "kimi", title: "Kimi", tint: Ink.Tile.mo) { lower in
            lower.contains("kimi") || lower.contains("moonshot")
        },
        Definition(id: "glm", title: "GLM", tint: Ink.Tile.dai) { lower in
            lower.contains("glm") || lower.contains("zhipu")
        },
        Definition(id: "minimax", title: "MiniMax", tint: Ink.Tile.yan) { lower in
            lower.contains("minimax") || lower.contains("abab")
        },
        Definition(id: "grok", title: "Grok", tint: Ink.Tile.mo) { lower in
            lower.contains("grok")
        },
    ]

    static func group(_ models: [String]) -> [Group] {
        var buckets: [String: [String]] = [:]
        var other: [String] = []
        for model in models {
            let lower = model.lowercased()
            if let def = definitions.first(where: { $0.matches(lower) }) {
                buckets[def.id, default: []].append(model)
            } else {
                other.append(model)
            }
        }
        var result: [Group] = []
        var chapter = 1
        for def in definitions {
            guard let items = buckets[def.id], !items.isEmpty else { continue }
            result.append(Group(
                id: def.id,
                number: String(format: "%02d", chapter),
                title: def.title,
                tint: def.tint,
                models: items
            ))
            chapter += 1
        }
        if !other.isEmpty {
            result.append(Group(
                id: "other",
                number: String(format: "%02d", chapter),
                title: L.t("services.otherModels"),
                tint: Ink.Tile.off,
                models: other
            ))
        }
        return result
    }
}

/// Unified type-specimen drawer for enabling/disabling catalog models by family and adding custom model IDs.
struct ManageModelsSheet: View {
    @ObservedObject var team: TeamModel
    let id: String

    @Environment(\.dismiss) private var dismiss
    @State private var search = ""
    @State private var filter: CatalogFilter = .all
    @State private var refreshing = false
    @State private var note: String?
    @State private var showingManual = false
    @State private var collapsedFamilies: Set<String> = []
    @State private var initializedCollapse = false

    private enum CatalogFilter: String, CaseIterable, Identifiable {
        case all, enabled
        var id: String { rawValue }
    }

    private var endpoint: Endpoint? { team.settings.endpoints.first { $0.id == id } }
    private var service: Service? { endpoint.flatMap(Service.of) }

    var body: some View {
        NavigationStack {
            ScrollView {
                if let endpoint {
                    content(endpoint)
                        .padding(.horizontal, Ink.Space.page)
                        .padding(.vertical, Ink.Space.l)
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .scrollEdgeEffectStyle(.soft, for: .vertical)
            .background(Ink.paper.ignoresSafeArea())
            .navigationTitle(L.t("settings.manageModels"))
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: L.t("servicePage.searchPrompt"))
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if let endpoint {
                        Button {
                            Haptics.light()
                            refresh(endpoint)
                        } label: {
                            DelayedProgressView(active: refreshing, controlSize: .regular) {
                                Image(systemName: "arrow.clockwise")
                            }
                        }
                        .disabled(refreshing)
                        .accessibilityLabel(L.t("settings.refreshImageModels"))
                    }
                    Button(L.t("actions.done")) {
                        Haptics.light()
                        dismiss()
                    }
                }
            }
            .onAppear {
                guard !initializedCollapse, let endpoint else { return }
                initializedCollapse = true
                let all = endpoint.allModels
                let groups = ModelFamilyCatalog.group(all)
                guard all.count > 24, groups.count > 2 else { return }
                let activeSet = Set(endpoint.models)
                let emptyFamilies = groups.filter { group in
                    !group.models.contains(where: activeSet.contains)
                }.map(\.id)
                if emptyFamilies.count < groups.count {
                    collapsedFamilies = Set(emptyFamilies)
                } else if let firstID = groups.first?.id {
                    collapsedFamilies = Set(emptyFamilies.filter { $0 != firstID })
                }
            }
        }
    }

    private func content(_ endpoint: Endpoint) -> some View {
        let all = endpoint.allModels
        let activeSet = Set(endpoint.models)
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let lowerQuery = query.lowercased()

        let matched = all.filter { model in
            let matchesQuery = lowerQuery.isEmpty
                || model.lowercased().contains(lowerQuery)
                || (endpoint.customName(for: model)?.lowercased().contains(lowerQuery) ?? false)
                || endpoint.displayName(for: model).lowercased().contains(lowerQuery)
            let matchesFilter = filter == .all || activeSet.contains(model)
            return matchesQuery && matchesFilter
        }
        let groups = ModelFamilyCatalog.group(matched)

        return VStack(alignment: .leading, spacing: Ink.Space.m) {
            filterRow(totalCount: all.count, enabledCount: endpoint.models.count)
            if showingManual {
                ManualModelEntryCard(hint: service?.modelHint ?? L.t("servicePage.manualModelHint")) { model in
                    addTyped(endpoint, model: model)
                }
                .transition(.opacity)
            }
            if let note {
                Text(note)
                    .font(Ink.footnote)
                    .foregroundStyle(Ink.inkSoft)
                    .padding(.horizontal, Ink.Space.xs)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if all.isEmpty {
                emptyCatalogCard(endpoint)
            } else if matched.isEmpty {
                quickAddCard(endpoint, query: query)
            } else {
                LazyVStack(alignment: .leading, spacing: Ink.Space.m) {
                    ForEach(groups) { group in
                        familyChapter(endpoint, group: group, activeSet: activeSet, forceOpen: !query.isEmpty || filter == .enabled || groups.count == 1)
                    }
                }
            }
        }
    }

    private func filterRow(totalCount: Int, enabledCount: Int) -> some View {
        HStack(spacing: Ink.Space.s) {
            SlidingCapsuleControl(selection: $filter, options: CatalogFilter.allCases, compact: true) { item in
                switch item {
                case .all: return L.format("services.filterAllCount", totalCount)
                case .enabled: return L.format("services.filterEnabledCount", enabledCount)
                }
            }
            Button {
                Haptics.light()
                withAnimation(Ink.Motion.settle) { showingManual.toggle() }
            } label: {
                Label(L.t("services.manualShort"), systemImage: showingManual ? "xmark" : "plus")
                    .font(.system(size: Ink.Size.small, weight: .semibold))
                    .foregroundStyle(showingManual ? Ink.accent : Ink.inkSoft)
                    .padding(.horizontal, Ink.Space.m)
                    .frame(height: 34 * UIScale.factor)
                    .background(showingManual ? Ink.accentWash : Ink.mine, in: Capsule())
            }
            .buttonStyle(.plain)
        }
    }

    private func familyChapter(
        _ endpoint: Endpoint,
        group: ModelFamilyCatalog.Group,
        activeSet: Set<String>,
        forceOpen: Bool
    ) -> some View {
        let isOpen = forceOpen || !collapsedFamilies.contains(group.id)
        let enabledInGroup = group.models.filter { activeSet.contains($0) }.count
        let firstModel = group.models.first

        return VStack(alignment: .leading, spacing: Ink.Space.xs) {
            Button {
                Haptics.tick(0.4)
                withAnimation(Ink.Motion.settle) {
                    if collapsedFamilies.contains(group.id) {
                        collapsedFamilies.remove(group.id)
                    } else {
                        collapsedFamilies.insert(group.id)
                    }
                }
            } label: {
                HStack(spacing: Ink.Space.s) {
                    Circle()
                        .fill(group.tint)
                        .frame(width: 7 * UIScale.factor, height: 7 * UIScale.factor)
                    Text(group.number)
                        .font(Ink.mono(Ink.Size.micro))
                        .foregroundStyle(Ink.inkFaint)
                    Text(group.title)
                        .font(.system(size: Ink.Size.small, weight: .semibold))
                        .foregroundStyle(Ink.ink)
                    Spacer(minLength: 0)
                    Text("\(enabledInGroup) / \(group.models.count)")
                        .font(Ink.mono(Ink.Size.micro, weight: .semibold))
                        .foregroundStyle(enabledInGroup > 0 ? Ink.accent : Ink.inkFaint)
                    if !forceOpen {
                        Image(systemName: isOpen ? "chevron.up" : "chevron.down")
                            .font(.system(size: Ink.Size.micro, weight: .semibold))
                            .foregroundStyle(Ink.inkFaint)
                    }
                }
                .padding(.horizontal, Ink.Space.xs)
                .padding(.vertical, Ink.Space.xs)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(forceOpen)

            if isOpen {
                LazyVStack(spacing: 0) {
                    ForEach(group.models, id: \.self) { model in
                        VStack(spacing: 0) {
                            if model != firstModel { Kit.rule(inset: Ink.Space.l) }
                            catalogRow(endpoint, model, enabled: activeSet.contains(model))
                        }
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: Ink.Radius.card, style: .continuous))
                .paperCard()
            }
        }
    }

    private func catalogRow(_ endpoint: Endpoint, _ model: String, enabled: Bool) -> some View {
        let custom = endpoint.customName(for: model)
        let titleFont: Font = Ink.mono(Ink.Size.sub, weight: enabled ? .semibold : .regular)
        return Button {
            Haptics.tick(0.5)
            withAnimation(Ink.Motion.settle) {
                if enabled {
                    team.setModels(endpoint.id, endpoint.models.filter { $0 != model })
                } else {
                    team.setModels(endpoint.id, endpoint.models + [model])
                }
            }
        } label: {
            HStack(spacing: Ink.Space.m) {
                Image(systemName: enabled ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: Ink.Size.title))
                    .foregroundStyle(enabled ? Ink.accent : Ink.inkFaint)
                VStack(alignment: .leading, spacing: Ink.Space.xs / 2) {
                    Text(custom ?? model)
                        .font(titleFont)
                        .foregroundStyle(Ink.ink)
                        .lineLimit(1)
                    if custom != nil {
                        Text(model)
                            .font(Ink.mono(Ink.Size.micro))
                            .foregroundStyle(Ink.inkFaint)
                            .lineLimit(1)
                    }
                    TraitChips(traits: endpoint.traits(model), positiveOnly: true, minimal: true)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, Ink.Space.l)
            .padding(.vertical, Ink.Space.m)
            .background(enabled ? Ink.accentWash.opacity(0.55) : Color.clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(TapStyle())
        .accessibilityAddTraits(enabled ? .isSelected : [])
    }

    private func emptyCatalogCard(_ endpoint: Endpoint) -> some View {
        VStack(alignment: .leading, spacing: Ink.Space.s) {
            Text(L.t("servicePage.catalogEmpty"))
                .font(Ink.secondary)
                .foregroundStyle(Ink.inkSoft)
            Button(L.t("services.syncModelsAction")) { refresh(endpoint) }
                .font(.system(size: Ink.Size.sub, weight: .semibold))
                .foregroundStyle(Ink.accent)
                .disabled(refreshing)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(Ink.Space.l)
        .paperCard()
    }

    private func quickAddCard(_ endpoint: Endpoint, query: String) -> some View {
        VStack(alignment: .leading, spacing: Ink.Space.m) {
            Text(query.isEmpty ? L.t("services.noActiveModels") : L.format("servicePage.catalogNoMatch", query))
                .font(Ink.footnote)
                .foregroundStyle(Ink.inkSoft)
            if !query.isEmpty {
                Button {
                    addTyped(endpoint, model: query)
                    search = ""
                } label: {
                    Label(L.format("services.quickAddModel", query), systemImage: "plus.circle.fill")
                        .font(.system(size: Ink.Size.sub, weight: .semibold))
                        .foregroundStyle(Ink.accent)
                        .frame(maxWidth: .infinity)
                        .frame(height: 40 * UIScale.factor)
                        .background(Ink.accentWash, in: Capsule())
                }
                .buttonStyle(PressStyle(haptic: false))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(Ink.Space.l)
        .paperCard()
    }

    private func addTyped(_ endpoint: Endpoint, model: String) {
        guard !endpoint.models.contains(model) else {
            let message = L.format("servicePage.modelAlreadyActive", model)
            note = message
            ToastCenter.shared.show(message, symbol: "checkmark.circle", tint: Ink.inkSoft)
            return
        }
        Haptics.tick(0.6)
        withAnimation(Ink.Motion.settle) { team.setModels(endpoint.id, endpoint.models + [model]) }
        let message = L.format("servicePage.modelAddedNotice", model)
        note = message
        ToastCenter.shared.show(message, symbol: "checkmark.circle.fill", tint: Ink.ok)
    }

    private func refresh(_ endpoint: Endpoint) {
        refreshing = true
        note = L.t("loading.fetchingModels")
        Task {
            do {
                let count = try await team.refreshModels(endpoint.id)
                let message = L.format("servicePage.catalogRefreshedNotice", count)
                note = message
                ToastCenter.shared.show(message, symbol: "checkmark.circle.fill", tint: Ink.ok)
            } catch {
                note = Explain.model(error, service: endpoint.name).displayTitle
            }
            refreshing = false
        }
    }
}

/// Isolated manual model-ID text input so typing does not re-evaluate the catalog list.
private struct ManualModelEntryCard: View {
    let hint: String
    let onAdd: (String) -> Void
    @State private var typed = ""

    private var clean: String {
        typed.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        HStack(spacing: Ink.Space.s) {
            TextField(hint, text: $typed)
                .font(Ink.mono(Ink.Size.sub))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.done)
                .onSubmit { submit() }
            Button(L.t("actions.add")) { submit() }
                .font(.system(size: Ink.Size.sub, weight: .semibold))
                .foregroundStyle(clean.isEmpty ? Ink.inkFaint : Ink.accent)
                .disabled(clean.isEmpty)
        }
        .padding(.horizontal, Ink.Space.l)
        .frame(minHeight: Kit.rowHeight)
        .paperCard()
    }

    private func submit() {
        let model = clean
        guard !model.isEmpty else { return }
        typed = ""
        onAdd(model)
    }
}
