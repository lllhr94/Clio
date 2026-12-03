import AgentKit
import Craft
import Foundation
import SwiftUI
import UIKit

/// One model service, styled as a Clio archival folio: header + ticket actions, upfront connection/auth, active models, and unified advanced appendix.
struct ServicePage: View {
    @ObservedObject var team: TeamModel
    let id: String
    @State private var currentID: String
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var note: String?
    @State private var probeOK: Bool?
    @State private var probeLatencyLabel: String?
    @State private var working = false
    @State private var managingModels = false
    @State private var showAdvanced = false
    @State private var showingPKCE = false
    @State private var showingChatGPTOAuth = false
    @State private var editing: String?
    @State private var removing = false
    @State private var deleted = false
    @State private var name = ""
    @State private var address = ""
    @State private var style: ThinkingStyle?
    @State private var newKey = ""
    @State private var revealedStoredKey: String?
    @State private var showingKeyPlain = false
    @State private var keySuffix: String?
    @State private var pausedOverride: Bool?
    @State private var cacheOverride: ServiceCacheTier?
    @State private var oauthRevision = 0
    @State private var extrasRevision = 0
    @State private var inFlightSave: Task<String?, Never>?
    @State private var pendingSavedFields: EndpointDraftFields?

    private struct EndpointDraftFields: Equatable {
        let name: String
        let address: String
        let style: ThinkingStyle?
        let kind: Endpoint.Kind?
    }

    init(team: TeamModel, id: String) {
        self.team = team
        self.id = id
        _currentID = State(initialValue: id)
    }

    private var endpoint: Endpoint? { team.settings.endpoints.first { $0.id == currentID } }
    private var service: Service? { endpoint.flatMap(Service.of) }

    var body: some View {
        ScrollView {
            if let endpoint {
                VStack(alignment: .leading, spacing: Ink.Space.l) {
                    folioHero(endpoint)
                    if let disabledReason = endpoint.disabledProtocolReason {
                        disabledBanner(disabledReason)
                    }
                    connectionAndAuthCard(endpoint)
                    inUse(endpoint)
                    advancedAppendix(endpoint)
                    Button(L.t("actions.deleteProvider"), role: .destructive) { removing = true }
                        .font(.system(size: Ink.Size.sub, weight: .medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, Ink.Space.m)
                }
                .padding(.horizontal, Ink.Space.page)
                .padding(.vertical, Ink.Space.l)
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .scrollEdgeEffectStyle(.soft, for: .vertical)
        .background(Ink.paper.ignoresSafeArea())
        .navigationTitle(endpoint?.name ?? L.t("settings.modelService"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if let endpoint {
                    let paused = pausedOverride ?? ServiceExtras.isPaused(endpoint.id)
                    Button {
                        activeBinding(for: endpoint).wrappedValue = paused
                    } label: {
                        HStack(spacing: Ink.Space.xs) {
                            Circle()
                                .fill(paused ? Ink.warn : Ink.ok)
                                .frame(width: 6 * UIScale.factor, height: 6 * UIScale.factor)
                            Text(paused ? L.t("services.paused") : L.t("services.gatewayOnline"))
                                .font(.system(size: Ink.Size.small, weight: .semibold))
                                .foregroundStyle(paused ? Ink.warn : Ink.ink)
                        }
                    }
                    .accessibilityLabel(L.t("services.pauseService"))
                    .accessibilityValue(paused ? L.t("services.paused") : L.t("services.gatewayOnline"))
                }
            }
        }
        .hitchPage("服务")
        .onAppear {
            guard let endpoint else { return }
            name = endpoint.name
            address = endpoint.baseURL
            style = endpoint.style
        }
        .onChange(of: currentID) {
            pausedOverride = nil
            cacheOverride = nil
            showingKeyPlain = false
            revealedStoredKey = nil
        }
        .onReceive(NotificationCenter.default.publisher(for: ProviderOAuthStore.didChangeNotification)) { _ in
            oauthRevision &+= 1
        }
        .onReceive(NotificationCenter.default.publisher(for: ServiceExtras.didChangeNotification)) { notification in
            if let changedID = notification.object as? String, changedID != currentID { return }
            pausedOverride = nil
            cacheOverride = nil
            extrasRevision &+= 1
        }
        .task(id: currentID) {
            guard !ProviderOAuthStore.isOAuthEndpoint(currentID) else {
                keySuffix = nil
                return
            }
            let key = await team.readAPIKey(for: currentID)
            guard !Task.isCancelled else { return }
            if let key, key.count > 8 {
                keySuffix = String(key.suffix(4))
            } else if let key, !key.isEmpty {
                keySuffix = key
            } else {
                keySuffix = nil
            }
        }
        .sheet(isPresented: $managingModels) {
            ManageModelsSheet(team: team, id: currentID)
        }
        .sheet(isPresented: $showingPKCE) {
            if let endpoint {
                ProviderPKCEOAuthSheet(team: team, existingEndpoint: endpoint) {
                    oauthRevision &+= 1
                }
            }
        }
        .sheet(isPresented: $showingChatGPTOAuth) {
            if let endpoint {
                ChatGPTOAuthSheet(team: team, existingEndpoint: endpoint) {
                    oauthRevision &+= 1
                }
            }
        }
        .sheet(item: Binding(get: { editing.map { Picked(model: $0) } }, set: { editing = $0?.model })) { picked in
            ModelSheet(team: team, endpointId: currentID, model: picked.model)
                .detentPaperBackdrop(initial: .large, detents: [.large])
        }
        .onDisappear {
            showingKeyPlain = false
            revealedStoredKey = nil
            if let endpoint, !removing, !deleted,
               name != endpoint.name || address != endpoint.baseURL || style != endpoint.style {
                let currentFields = EndpointDraftFields(name: name, address: address, style: style, kind: nil)
                if let pendingSavedFields,
                   pendingSavedFields.name == currentFields.name,
                   pendingSavedFields.address == currentFields.address,
                   pendingSavedFields.style == currentFields.style {
                    return
                }
                let targetID = endpoint.id
                let trimmedKey = newKey.trimmingCharacters(in: .whitespacesAndNewlines)
                let previousSave = inFlightSave
                let modelTeam = team
                Task {
                    let prevID = await previousSave?.value
                    let activeID = prevID ?? targetID
                    _ = await modelTeam.editEndpointAsync(
                        activeID,
                        name: currentFields.name,
                        baseURL: currentFields.address,
                        style: currentFields.style,
                        key: trimmedKey.isEmpty ? nil : trimmedKey
                    )
                }
            }
        }
        .confirmationDialog(L.format("servicePage.removeConfirm", endpoint?.name ?? ""), isPresented: $removing, titleVisibility: .visible) {
            Button(L.t("actions.delete"), role: .destructive) {
                deleted = true
                Task {
                    _ = await inFlightSave?.value
                    if await team.removeEndpointAsync(currentID) {
                        dismiss()
                    } else {
                        deleted = false
                        note = L.t("servicePage.settingsSaveFailed")
                        Haptics.lock()
                    }
                }
            }
            Button(L.t("actions.cancel"), role: .cancel) {}
        }
    }

    private struct Picked: Identifiable {
        var model: String
        var id: String { model }
    }

    private func activeBinding(for endpoint: Endpoint) -> Binding<Bool> {
        let paused = pausedOverride ?? ServiceExtras.isPaused(endpoint.id)
        return Binding(
            get: { !paused },
            set: { nextActive in
                Haptics.tick(0.45)
                ServiceExtras.setPaused(!nextActive, for: endpoint.id)
                pausedOverride = !nextActive
            }
        )
    }

    private func disabledBanner(_ reason: String) -> some View {
        Text(reason)
            .font(Ink.secondary)
            .foregroundStyle(Ink.stop)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(Ink.Space.l)
            .background(Ink.stopWash, in: RoundedRectangle(cornerRadius: Ink.Radius.card, style: .continuous))
    }

    // MARK: 1. Archival Folio Header + Ticket Action Bar

    private func folioHero(_ endpoint: Endpoint) -> some View {
        let _ = oauthRevision
        let paused = pausedOverride ?? ServiceExtras.isPaused(endpoint.id)
        let oauthMeta = ProviderOAuthStore.meta(for: endpoint.id)
        let keyPageURL = service?.keyPage.flatMap { URL(string: $0) }
        let isMagpie = service?.id == "magpie"

        return VStack(spacing: 0) {
            Rectangle()
                .fill(ServicePigment.spineColor(for: endpoint))
                .frame(height: 3.5 * UIScale.factor)

            HStack(alignment: .top, spacing: Ink.Space.m) {
                ServiceIcon(service: service, size: 44 * UIScale.factor, name: endpoint.name)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: Ink.Space.xs) {
                    Text(endpoint.name)
                        .font(Ink.mark(Ink.Size.title, bold: true))
                        .foregroundStyle(Ink.ink)
                        .lineLimit(1)
                    folioStatusRow(endpoint, paused: paused, oauthMeta: oauthMeta)
                }

                Spacer(minLength: Ink.Space.xs)

                folioCornerLedger(endpoint, isMagpie: isMagpie)
            }
            .padding(Ink.Space.l)

            DashedHairline()
                .padding(.horizontal, Ink.Space.l)

            HStack(spacing: 0) {
                ticketAction(
                    title: working ? L.t("services.probingShort") : L.t("services.probeAction"),
                    icon: probeOK == true ? "checkmark" : "bolt",
                    tint: probeOK == true ? Ink.ok : Ink.accent
                ) {
                    probe(endpoint)
                }

                ticketDivider

                ticketAction(
                    title: L.t("services.syncModelsAction"),
                    icon: "arrow.clockwise",
                    tint: Ink.ink
                ) {
                    refresh(endpoint)
                }

                if let keyPageURL {
                    ticketDivider
                    ticketAction(
                        title: isMagpie ? L.t("services.officialSite") : L.t("servicePage.manageKeys"),
                        icon: "arrow.up.right",
                        tint: Ink.inkSoft
                    ) {
                        openURL(keyPageURL)
                    }
                }
            }

            if let note {
                Kit.rule(inset: Ink.Space.l)
                Text(note)
                    .font(Ink.footnote)
                    .foregroundStyle(probeOK == false ? Ink.stop : Ink.inkSoft)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, Ink.Space.l)
                    .padding(.vertical, Ink.Space.m)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: Ink.Radius.card, style: .continuous))
        .paperCard()
    }

    private func folioStatusRow(_ endpoint: Endpoint, paused: Bool, oauthMeta: ProviderOAuthMeta?) -> some View {
        let dotColor: Color
        let statusLabel: String
        if !endpoint.isActiveProtocol {
            dotColor = Ink.stop
            statusLabel = L.t("services.inactive")
        } else if paused {
            dotColor = Ink.warn
            statusLabel = L.t("services.paused")
        } else if oauthMeta?.needsReauth == true {
            dotColor = Ink.warn
            statusLabel = L.t("services.oauthReauthNeeded")
        } else if let latency = probeLatencyLabel, probeOK == true {
            dotColor = Ink.ok
            statusLabel = latency
        } else {
            dotColor = Ink.ok
            statusLabel = L.t("services.active")
        }

        return HStack(spacing: Ink.Space.xs) {
            Circle()
                .fill(dotColor)
                .frame(width: 6.5 * UIScale.factor, height: 6.5 * UIScale.factor)
            Text(statusLabel)
                .font(.system(size: Ink.Size.small, weight: .semibold))
                .foregroundStyle(dotColor)
                .lineLimit(1)
            Text("·")
                .foregroundStyle(Ink.inkFaint)
            Text(endpoint.kind.shortProtocolTitle)
                .font(.system(size: Ink.Size.small))
                .foregroundStyle(Ink.inkSoft)
                .lineLimit(1)
        }
    }

    @ViewBuilder
    private func folioCornerLedger(_ endpoint: Endpoint, isMagpie: Bool) -> some View {
        if Balance.source(baseURL: endpoint.baseURL) != nil && team.phase != .demo && endpoint.isActiveProtocol {
            VStack(alignment: .trailing, spacing: Ink.Space.xs / 2) {
                ServiceBalanceLine(team: team, endpoint: endpoint, compactLedger: true)
                if let dashboard = Balance.dashboard(baseURL: endpoint.baseURL) {
                    Link(destination: dashboard) {
                        HStack(spacing: 2) {
                            Text(L.t("services.accountDashboard"))
                            Image(systemName: "arrow.up.right")
                        }
                        .font(.system(size: Ink.Size.micro, weight: .semibold))
                        .foregroundStyle(Ink.accent)
                    }
                }
            }
        } else if let port = URL(string: endpoint.baseURL)?.port {
            VStack(alignment: .trailing, spacing: 2) {
                Text(verbatim: ":\(port)")
                    .font(Ink.mono(Ink.Size.sub, weight: .semibold))
                    .foregroundStyle(Ink.ink)
                if isMagpie {
                    Text("Magpie")
                        .font(.system(size: Ink.Size.micro))
                        .foregroundStyle(Ink.inkFaint)
                }
            }
        }
    }

    private var ticketDivider: some View {
        Rectangle()
            .fill(Ink.rule)
            .frame(width: 0.5, height: 22 * UIScale.factor)
    }

    private func ticketAction(title: String, icon: String, tint: Color, action: @escaping () -> Void) -> some View {
        Button {
            Haptics.light()
            action()
        } label: {
            HStack(spacing: Ink.Space.xs) {
                Image(systemName: icon)
                    .font(.system(size: Ink.Size.small, weight: .semibold))
                Text(title)
                    .font(.system(size: Ink.Size.small, weight: .semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(tint)
            .frame(maxWidth: .infinity)
            .frame(height: 44 * UIScale.factor)
            .contentShape(Rectangle())
        }
        .buttonStyle(TapStyle())
        .disabled(working)
    }

    // MARK: 2. Upfront Connection & Key / OAuth Auth Card

    private func isChatGPTOAuth(_ endpoint: Endpoint, meta: ProviderOAuthMeta?) -> Bool {
        meta?.providerKind == ChatGPTOAuthContract.providerKind || endpoint.service == "chatgpt"
    }

    private func connectionAndAuthCard(_ endpoint: Endpoint) -> some View {
        let _ = oauthRevision
        let oauthMeta = ProviderOAuthStore.meta(for: endpoint.id)
        let isChatGPT = isChatGPTOAuth(endpoint, meta: oauthMeta)
        return VStack(alignment: .leading, spacing: Ink.Space.s) {
            SectionTitle((oauthMeta != nil || isChatGPT) ? L.t("services.oauthAccountSection") : L.t("settings.connectionAndKey"))
            VStack(alignment: .leading, spacing: Ink.Space.m) {
                stackedField(L.t("servicePage.nameLabel")) {
                    TextField(L.t("servicePage.nameLabel"), text: $name)
                        .font(.system(size: Ink.Size.sub))
                        .onSubmit { Task { await save(endpoint) } }
                }

                Kit.rule(inset: 0)

                stackedField(L.t("servicePage.addressLabel")) {
                    VStack(alignment: .leading, spacing: Ink.Space.s) {
                        if isChatGPT {
                            twoToneResolvedPath(endpoint)
                            Text(L.t("services.chatgptAddressLocked"))
                                .font(.system(size: Ink.Size.micro))
                                .foregroundStyle(Ink.inkFaint)
                        } else {
                            TextField("https://…", text: $address)
                                .font(Ink.mono(Ink.Size.sub))
                                .keyboardType(.URL)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .onSubmit { Task { await save(endpoint) } }

                            if let service, service.addresses.count > 1 {
                                regionPills(service: service, endpoint: endpoint)
                            }

                            twoToneResolvedPath(endpoint)
                        }
                    }
                }

                Kit.rule(inset: 0)

                if let oauthMeta {
                    oauthAccountBlock(endpoint, meta: oauthMeta)
                } else if isChatGPT {
                    chatgptSignedOutBlock
                } else {
                    apiKeyBlock(endpoint)
                }
            }
            .padding(Ink.Space.l)
            .paperCard()
        }
    }

    private var chatgptSignedOutBlock: some View {
        VStack(alignment: .leading, spacing: Ink.Space.m) {
            Text(L.t("services.chatgptSignedOutNote"))
                .font(Ink.footnote)
                .foregroundStyle(Ink.inkSoft)
                .fixedSize(horizontal: false, vertical: true)
            Button {
                Haptics.light()
                showingChatGPTOAuth = true
            } label: {
                Label(L.t("services.chatgptTitle"), systemImage: "person.badge.key")
                    .font(.system(size: Ink.Size.small, weight: .semibold))
                    .foregroundStyle(Ink.accent)
                    .padding(.horizontal, Ink.Space.m)
                    .frame(height: 36 * UIScale.factor)
                    .background(Ink.accentWash, in: Capsule())
            }
            .buttonStyle(PressStyle(haptic: false, grow: 4))
        }
    }

    private func regionPills(service: Service, endpoint: Endpoint) -> some View {
        HStack(spacing: Ink.Space.s) {
            ForEach(service.addresses, id: \.url) { option in
                Button(option.label) {
                    Haptics.tick(0.5)
                    address = option.url
                    Task { await save(endpoint) }
                }
                .font(.system(size: Ink.Size.micro, weight: .medium))
                .foregroundStyle(address == option.url ? Ink.accent : Ink.inkSoft)
                .padding(.horizontal, Ink.Space.m)
                .frame(height: 26 * UIScale.factor)
                .background(address == option.url ? Ink.accentWash : Ink.mine, in: Capsule())
            }
        }
    }

    private func twoToneResolvedPath(_ endpoint: Endpoint) -> some View {
        var base = address.trimmingCharacters(in: .whitespacesAndNewlines)
        while base.hasSuffix("/") { base.removeLast() }
        return HStack(spacing: 0) {
            Text(base)
                .foregroundStyle(Ink.inkSoft)
            Text(endpoint.kind.defaultRoutePath)
                .foregroundStyle(Ink.accent)
        }
        .font(Ink.mono(Ink.Size.micro))
        .lineLimit(2)
        .padding(.horizontal, Ink.Space.m)
        .padding(.vertical, Ink.Space.xs)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Ink.surfaceSubtle, in: RoundedRectangle(cornerRadius: Ink.Radius.small, style: .continuous))
    }

    private func oauthAccountBlock(_ endpoint: Endpoint, meta: ProviderOAuthMeta) -> some View {
        let isChatGPT = isChatGPTOAuth(endpoint, meta: meta)
        let subtitle: String
        if meta.needsReauth {
            subtitle = meta.lastError ?? L.t("services.oauthReauthNeeded")
        } else if isChatGPT {
            subtitle = L.t("services.chatgptPlanAuthorized")
        } else {
            subtitle = meta.callbackMode.title
        }
        return VStack(alignment: .leading, spacing: Ink.Space.m) {
            HStack(spacing: Ink.Space.s) {
                Circle()
                    .fill(meta.needsReauth ? Ink.warn : Ink.ok)
                    .frame(width: 7 * UIScale.factor, height: 7 * UIScale.factor)
                VStack(alignment: .leading, spacing: 2) {
                    Text(meta.accountLabel ?? L.t("services.oauthSignedInTag"))
                        .font(.system(size: Ink.Size.sub, weight: .semibold))
                        .foregroundStyle(Ink.ink)
                        .lineLimit(1)
                    Text(subtitle)
                        .font(.system(size: Ink.Size.micro))
                        .foregroundStyle(meta.needsReauth ? Ink.warn : Ink.inkFaint)
                }
                Spacer(minLength: 0)
            }

            HStack(spacing: Ink.Space.s) {
                Button {
                    Haptics.light()
                    if isChatGPT {
                        showingChatGPTOAuth = true
                    } else {
                        showingPKCE = true
                    }
                } label: {
                    Label(L.t("services.oauthReauthorize"), systemImage: "arrow.triangle.2.circlepath")
                        .font(.system(size: Ink.Size.small, weight: .semibold))
                        .foregroundStyle(Ink.accent)
                        .padding(.horizontal, Ink.Space.m)
                        .frame(height: 36 * UIScale.factor)
                        .background(Ink.accentWash, in: Capsule())
                }
                .buttonStyle(PressStyle(haptic: false, grow: 4))

                Button(role: .destructive) {
                    Haptics.light()
                    team.signOutOAuth(for: endpoint.id)
                    oauthRevision &+= 1
                    keySuffix = nil
                    revealedStoredKey = nil
                } label: {
                    Text(L.t("services.oauthSignOut"))
                        .font(.system(size: Ink.Size.small, weight: .medium))
                        .foregroundStyle(Ink.stop)
                        .padding(.horizontal, Ink.Space.m)
                        .frame(height: 36 * UIScale.factor)
                        .background(Ink.stopWash, in: Capsule())
                }
                .buttonStyle(PressStyle(haptic: false, grow: 4))
            }
        }
    }

    private func apiKeyBlock(_ endpoint: Endpoint) -> some View {
        VStack(alignment: .leading, spacing: Ink.Space.s) {
            stackedField(L.t("servicePage.keyLabel")) {
                HStack(spacing: Ink.Space.s) {
                    if showingKeyPlain {
                        if newKey.isEmpty, let revealedStoredKey {
                            Text(revealedStoredKey)
                                .font(Ink.mono(Ink.Size.small))
                                .foregroundStyle(Ink.ink)
                                .lineLimit(1)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        } else {
                            TextField(maskedKey, text: $newKey)
                                .font(Ink.mono(Ink.Size.sub))
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                        }
                    } else {
                        SecureField(maskedKey, text: $newKey)
                            .font(Ink.mono(Ink.Size.sub))
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }

                    Button {
                        Haptics.tick(0.4)
                        toggleKeyReveal(endpoint)
                    } label: {
                        Image(systemName: showingKeyPlain ? "eye.slash" : "eye")
                            .font(.system(size: Ink.Size.small, weight: .medium))
                            .foregroundStyle(Ink.inkSoft)
                            .frame(width: 30 * UIScale.factor, height: 30 * UIScale.factor)
                            .background(Ink.surfaceSubtle, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(showingKeyPlain ? L.t("services.hideKey") : L.t("services.revealKey"))

                    Button {
                        if let pasted = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines), !pasted.isEmpty {
                            newKey = pasted
                            Haptics.tick(0.5)
                        }
                    } label: {
                        Image(systemName: "doc.on.clipboard")
                            .font(.system(size: Ink.Size.small, weight: .medium))
                            .foregroundStyle(Ink.accent)
                            .frame(width: 30 * UIScale.factor, height: 30 * UIScale.factor)
                            .background(Ink.accentWash, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L.t("services.pasteKey"))

                    if !newKey.isEmpty {
                        Button(L.t("actions.replaceKey")) { replaceKey(endpoint) }
                            .font(.system(size: Ink.Size.small, weight: .semibold))
                            .foregroundStyle(Ink.accent)
                    }
                }
            }

            HStack(spacing: Ink.Space.s) {
                Text(L.t("settings.keyStorageNote"))
                    .font(.system(size: Ink.Size.micro))
                    .foregroundStyle(Ink.inkFaint)
                Spacer(minLength: Ink.Space.xs)
                Button {
                    Haptics.light()
                    showingPKCE = true
                } label: {
                    Text(L.t("services.oauthSwitchToPKCE"))
                        .font(.system(size: Ink.Size.micro, weight: .semibold))
                        .foregroundStyle(Ink.accent)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func toggleKeyReveal(_ endpoint: Endpoint) {
        if showingKeyPlain {
            showingKeyPlain = false
            revealedStoredKey = nil
            return
        }
        showingKeyPlain = true
        guard newKey.isEmpty else { return }
        Task {
            let stored = await team.readAPIKey(for: endpoint)
            if !Task.isCancelled && showingKeyPlain {
                revealedStoredKey = stored
            }
        }
    }

    private func stackedField<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: Ink.Space.xs) {
            Text(title)
                .font(.system(size: Ink.Size.micro, weight: .semibold))
                .foregroundStyle(Ink.inkFaint)
            content()
        }
    }

    // MARK: 3. Enabled models

    private func inUse(_ endpoint: Endpoint) -> some View {
        ServiceActiveModelsSection(
            endpoint: endpoint,
            defaultModelRef: team.settings.defaultModel,
            onEdit: { editing = $0 },
            onManage: { managingModels = true },
            onSetDefault: { model in
                Haptics.tick(0.5)
                team.setDefaultModel("\(endpoint.id)/\(model)")
            },
            onRemove: { model in
                withAnimation(Ink.Motion.settle) {
                    team.setModels(endpoint.id, endpoint.models.filter { $0 != model })
                }
            }
        )
    }

    // MARK: 4. Unified Folded Appendix (Advanced)

    private func advancedAppendix(_ endpoint: Endpoint) -> some View {
        let _ = extrasRevision
        let badges = advancedActiveBadges(endpoint)
        return VStack(alignment: .leading, spacing: 0) {
            Button {
                Haptics.light()
                withAnimation(Ink.Motion.settle) { showAdvanced.toggle() }
            } label: {
                HStack(spacing: Ink.Space.m) {
                    VStack(alignment: .leading, spacing: Ink.Space.xs / 2) {
                        HStack(spacing: Ink.Space.s) {
                            Text(L.t("settings.advanced"))
                                .font(.system(size: Ink.Size.sub, weight: .semibold))
                                .foregroundStyle(Ink.ink)
                            if let firstBadge = badges.first {
                                Text(firstBadge)
                                    .font(.system(size: Ink.Size.micro, weight: .semibold))
                                    .foregroundStyle(Ink.accent)
                                    .padding(.horizontal, Ink.Space.s)
                                    .padding(.vertical, 2)
                                    .background(Ink.accentWash, in: Capsule())
                            }
                        }
                        Text(L.t("services.advancedSubtitle"))
                            .font(.system(size: Ink.Size.micro))
                            .foregroundStyle(Ink.inkFaint)
                            .lineLimit(1)
                    }
                    Spacer(minLength: Ink.Space.s)
                    Image(systemName: showAdvanced ? "chevron.up" : "chevron.down")
                        .font(.system(size: Ink.Size.small, weight: .semibold))
                        .foregroundStyle(Ink.inkFaint)
                }
                .padding(.horizontal, Ink.Space.l)
                .padding(.vertical, Ink.Space.m)
                .contentShape(Rectangle())
            }
            .buttonStyle(TapStyle())

            if showAdvanced {
                Kit.rule(inset: Ink.Space.l)
                VStack(alignment: .leading, spacing: Ink.Space.m) {
                    protocolPickerRow(endpoint)
                    if endpoint.kind == .anthropic {
                        Kit.rule(inset: 0)
                        promptCacheRow(endpoint)
                    }
                    if endpoint.kind.supportsThinkingStyleSelection {
                        Kit.rule(inset: 0)
                        thinkingStyleRow(endpoint)
                        Text(thinkingLevelsSummary(endpoint))
                            .font(Ink.footnote)
                            .foregroundStyle(Ink.inkSoft)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Kit.rule(inset: 0)
                    ServiceHeaderEditor(endpointID: endpoint.id)
                        .id(endpoint.id)
                    Kit.rule(inset: 0)
                    ServiceExtraBodyEditor(endpointID: endpoint.id)
                        .id("extra-\(endpoint.id)")
                    if endpoint.overrides?.isEmpty == false {
                        Kit.rule(inset: 0)
                        resetOverridesButton(endpoint)
                    }
                }
                .padding(Ink.Space.l)
                .transition(.opacity)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: Ink.Radius.card, style: .continuous))
        .paperCard()
    }

    private func advancedActiveBadges(_ endpoint: Endpoint) -> [String] {
        var tags: [String] = []
        if endpoint.kind == .anthropic {
            let tier = cacheOverride ?? ServiceExtras.cacheTier(endpoint.id, fallback: endpoint.usesPromptCache ? .fiveMinutes : .off)
            if tier != .off {
                let name = tier == .oneHour ? L.t("services.cacheOneHour") : L.t("services.cacheFiveMinutes")
                tags.append("\(L.t("services.cacheTier")) \(name)")
            }
        }
        let headerCount = ServiceExtras.customHeaders(endpoint.id).count
        if headerCount > 0 { tags.append("\(headerCount) 请求头") }
        if !ServiceExtras.extraBodyJSON(endpoint.id).isEmpty { tags.append("Extra Body") }
        return tags
    }

    private func protocolPickerRow(_ endpoint: Endpoint) -> some View {
        VStack(alignment: .leading, spacing: Ink.Space.s) {
            HStack {
                Text(L.t("settings.apiType"))
                    .font(.system(size: Ink.Size.sub))
                    .foregroundStyle(Ink.ink)
                Spacer()
                Text(endpoint.kind.displayTitle)
                    .font(.system(size: Ink.Size.small))
                    .foregroundStyle(endpoint.isActiveProtocol ? Ink.inkSoft : Ink.stop)
            }
            if Endpoint.Kind.selectableKinds.contains(endpoint.kind) {
                SlidingCapsuleControl(
                    selection: Binding(
                        get: { endpoint.kind },
                        set: { next in switchProtocol(endpoint, to: next) }
                    ),
                    options: Endpoint.Kind.selectableKinds,
                    compact: true
                ) { kind in
                    kind.shortProtocolTitle
                }
            }
        }
    }

    private func switchProtocol(_ endpoint: Endpoint, to nextKind: Endpoint.Kind) {
        guard nextKind != endpoint.kind else { return }
        Haptics.tick(0.5)
        let previousAddress = address
        if service?.id == "magpie" {
            var adjusted = address.trimmingCharacters(in: .whitespacesAndNewlines)
            while adjusted.hasSuffix("/") { adjusted.removeLast() }
            if nextKind == .anthropic {
                if adjusted.hasSuffix("/v1") {
                    adjusted = String(adjusted.dropLast(3))
                }
            } else if !adjusted.isEmpty && !adjusted.hasSuffix("/v1") {
                adjusted += "/v1"
            }
            if !adjusted.isEmpty {
                address = adjusted
            }
        }
        Task {
            if await save(endpoint, kind: nextKind) != nil {
                ToastCenter.shared.show(L.format("services.protocolSwitched", nextKind.shortProtocolTitle), symbol: "arrow.triangle.branch", tint: Ink.ok)
            } else {
                address = previousAddress
            }
        }
    }

    private func resetOverridesButton(_ endpoint: Endpoint) -> some View {
        Button {
            Haptics.tick(0.5)
            team.resetAllTraitsToCatalog(for: endpoint.id)
            note = "已将此服务下所有模型的能力恢复为跟随目录。"
        } label: {
            HStack(spacing: Ink.Space.s) {
                Image(systemName: "arrow.uturn.backward")
                    .font(.system(size: Ink.Size.sub, weight: .medium))
                Text("恢复跟随目录")
                    .font(.system(size: Ink.Size.sub, weight: .medium))
                Spacer()
            }
            .foregroundStyle(Ink.accent)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func promptCacheRow(_ endpoint: Endpoint) -> some View {
        let stops: [Stop<ServiceCacheTier>] = [
            Stop(value: .off, name: L.t("services.cacheOff")),
            Stop(value: .fiveMinutes, name: L.t("services.cacheFiveMinutes")),
            Stop(value: .oneHour, name: L.t("services.cacheOneHour")),
        ]
        let current = cacheOverride ?? ServiceExtras.cacheTier(endpoint.id, fallback: endpoint.usesPromptCache ? .fiveMinutes : .off)
        return StopRow(
            title: L.t("services.cacheTier"),
            value: Binding(
                get: { cacheOverride ?? current },
                set: { tier in
                    ServiceExtras.setCacheTier(tier, for: endpoint.id)
                    if endpoint.usesPromptCache != (tier != .off) { team.setPromptCache(endpoint.id, enabled: tier != .off) }
                    cacheOverride = tier
                }
            ),
            stops: stops
        )
        .id(endpoint.id)
    }

    private func thinkingStyleRow(_ endpoint: Endpoint) -> some View {
        let followLabel = L.format("servicePage.followServiceStyle", endpoint.thinkingStyleGuess.title)
        return HStack(alignment: .top, spacing: Ink.Space.m) {
            VStack(alignment: .leading, spacing: Ink.Space.xs / 2) {
                Text(L.t("settings.thinkingFormat"))
                    .font(.system(size: Ink.Size.sub))
                    .foregroundStyle(Ink.ink)
                Text(L.t("settings.thinkingFormatNote"))
                    .font(Ink.footnote)
                    .foregroundStyle(Ink.inkFaint)
            }
            Spacer(minLength: Ink.Space.s)
            Menu {
                Button {
                    style = nil
                    Task { await save(endpoint) }
                } label: {
                    if style == nil {
                        Label(followLabel, systemImage: "checkmark")
                    } else {
                        Text(followLabel)
                    }
                }
                ForEach(ThinkingStyle.allCases, id: \.self) { option in
                    Button {
                        style = option
                        Task { await save(endpoint) }
                    } label: {
                        if style == option {
                            Label(option.title, systemImage: "checkmark")
                        } else {
                            Text(option.title)
                        }
                    }
                }
            } label: {
                HStack(spacing: Ink.Space.xs) {
                    Text(style?.title ?? L.t("settings.providerDefault"))
                        .font(.system(size: Ink.Size.sub, weight: .medium))
                        .foregroundStyle(Ink.accent)
                        .lineLimit(1)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: Ink.Size.micro, weight: .semibold))
                        .foregroundStyle(Ink.inkFaint)
                }
            }
        }
    }

    private func thinkingLevelsSummary(_ endpoint: Endpoint) -> String {
        let effective = style ?? endpoint.thinkingStyleGuess
        if effective == .none {
            return L.t("servicePage.thinkingNoneSummary")
        }
        let offered = effective.levels(thinks: true).map(\.title).joined(separator: " · ")
        return L.format("servicePage.thinkingOfferedSummary", offered)
    }

    private var maskedKey: String {
        guard let keySuffix else { return L.t("servicePage.pasteNewKey") }
        return L.format("servicePage.savedKeyPlaceholder", keySuffix)
    }

    @discardableResult
    private func save(_ endpoint: Endpoint, quiet: Bool = false, kind: Endpoint.Kind? = nil) async -> String? {
        let previous = inFlightSave
        let targetFields = EndpointDraftFields(name: name, address: address, style: style, kind: kind)
        pendingSavedFields = targetFields
        let task = Task<String?, Never> {
            let prevID = await previous?.value
            let activeEndpoint = prevID.flatMap { id in team.settings.endpoints.first { $0.id == id } }
                ?? team.settings.endpoints.first { $0.id == endpoint.id }
                ?? endpoint
            let trimmedKey = newKey.trimmingCharacters(in: .whitespacesAndNewlines)
            let outcome = await team.editEndpointAsync(
                activeEndpoint.id,
                name: targetFields.name,
                baseURL: targetFields.address,
                style: targetFields.style,
                key: trimmedKey.isEmpty ? nil : trimmedKey,
                kind: targetFields.kind
            )
            return handleEditOutcome(outcome, trimmedKey: trimmedKey, quiet: quiet)
        }
        inFlightSave = task
        let result = await task.value
        if let pendingSavedFields, pendingSavedFields == targetFields {
            self.pendingSavedFields = nil
        }
        return result
    }

    private func handleEditOutcome(_ outcome: EndpointKeyEditOutcome, trimmedKey: String, quiet: Bool) -> String? {
        switch outcome {
        case .saved(let nextID, let normalizedURL, let keyUpdated):
            currentID = nextID
            address = normalizedURL
            if keyUpdated {
                keySuffix = trimmedKey.count > 8 ? String(trimmedKey.suffix(4)) : trimmedKey
                newKey = ""
                revealedStoredKey = nil
                showingKeyPlain = false
            }
            if note == L.t("servicePage.invalidAddress")
                || note == L.t("servicePage.keyRequiredForNewHost")
                || note == L.t("servicePage.keySaveFailed")
                || note == L.t("servicePage.settingsSaveFailed") {
                note = nil
            }
            return nextID
        case .invalidAddress:
            if !quiet {
                note = L.t("servicePage.invalidAddress")
                Haptics.lock()
            }
            return nil
        case .keyRequiredForNewHost:
            if !quiet {
                note = L.t("servicePage.keyRequiredForNewHost")
                Haptics.lock()
            }
            return nil
        case .keySaveFailed:
            if !quiet {
                note = L.t("servicePage.keySaveFailed")
                Haptics.lock()
            }
            return nil
        case .settingsSaveFailed:
            if !quiet {
                note = L.t("servicePage.settingsSaveFailed")
                Haptics.lock()
            }
            return nil
        }
    }

    private func replaceKey(_ endpoint: Endpoint) {
        let key = newKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        Task {
            guard await save(endpoint) != nil else { return }
            Haptics.thud()
            let message = L.t("servicePage.keyReplacedNotice")
            note = message
            ToastCenter.shared.show(message, symbol: "key.fill", tint: Ink.ok)
        }
    }

    // MARK: Actions

    private func refresh(_ endpoint: Endpoint) {
        guard !working else { return }
        working = true
        Task {
            defer { working = false }
            guard let activeID = await save(endpoint) else { return }
            let current = team.settings.endpoints.first { $0.id == activeID } ?? endpoint
            note = L.t("loading.fetchingModels")
            do {
                let count = try await team.refreshModels(current.id)
                let fresh = team.settings.endpoints.first { $0.id == current.id }
                let active = Set(fresh?.models ?? [])
                let waiting = (fresh?.listed ?? []).filter { !active.contains($0) }.count
                note = waiting > 0
                    ? L.format("servicePage.modelsFetchedMore", count, waiting)
                    : L.format("servicePage.modelsFetchedSummary", count)
                ToastCenter.shared.show(L.format("servicePage.catalogRefreshedNotice", count), symbol: "checkmark.circle.fill", tint: Ink.ok)
            } catch {
                note = Explain.model(error, service: current.name).displayTitle
            }
        }
    }

    private func probe(_ endpoint: Endpoint) {
        guard !working else { return }
        working = true
        Task {
            defer { working = false }
            guard let activeID = await save(endpoint) else { return }
            let current = team.settings.endpoints.first { $0.id == activeID } ?? endpoint
            guard let model = (team.resolveActive(team.settings.defaultModel).flatMap { $0.endpoint.id == current.id ? $0.model : nil }) ?? current.models.first else {
                note = L.t("servicePage.noActiveModelsForProbe")
                probeOK = false
                return
            }
            note = L.format("servicePage.probingModel", model)
            let started = ContinuousClock.now
            let result = await team.probe(current, model: model)
            let elapsed = started.duration(to: ContinuousClock.now)
            let seconds = max(0, Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18)
            note = result.note
            probeOK = result.ok
            if result.ok {
                let ms = max(1, Int((seconds * 1000).rounded()))
                probeLatencyLabel = "\(ms)ms"
                Haptics.thud()
            } else {
                probeLatencyLabel = nil
                Haptics.lock()
            }
        }
    }
}

private struct ServiceActiveModelsSection: View {
    let endpoint: Endpoint
    let defaultModelRef: String?
    let onEdit: (String) -> Void
    let onManage: () -> Void
    let onSetDefault: (String) -> Void
    let onRemove: (String) -> Void

    @State private var searchText = ""
    @State private var starRevision = 0

    private var displayedModels: [String] {
        _ = starRevision
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let matching: [String]
        if q.isEmpty {
            matching = endpoint.models
        } else {
            matching = endpoint.models.filter { model in
                model.lowercased().contains(q)
                    || endpoint.distinguishableDisplayName(for: model).lowercased().contains(q)
            }
        }
        return matching.sorted { lhs, rhs in
            let lStar = StarredModelsStore.isStarred("\(endpoint.id)/\(lhs)")
            let rStar = StarredModelsStore.isStarred("\(endpoint.id)/\(rhs)")
            if lStar != rStar { return lStar }
            return false
        }
    }

    var body: some View {
        let activeSet = Set(endpoint.models)
        let totalCatalog = max(endpoint.allModels.count, endpoint.models.count)
        let restCount = (endpoint.listed ?? []).filter { !activeSet.contains($0) }.count
        let manageLine = restCount > 0
            ? L.format("settings.manageModelsMoreLine", restCount)
            : L.t("settings.manageModelsLine")
        let service = Service.of(endpoint)
        let listedSet = endpoint.listed.map(Set.init)
        return VStack(alignment: .leading, spacing: Ink.Space.s) {
            HStack(alignment: .firstTextBaseline) {
                SectionTitle("\(L.t("settings.activeModels")) · \(endpoint.models.count)")
                Spacer(minLength: 0)
                Button {
                    Haptics.light()
                    onManage()
                } label: {
                    HStack(spacing: 2) {
                        Text(L.format("services.manageAllModels", totalCatalog))
                        Image(systemName: "chevron.right")
                            .font(.system(size: Ink.Size.micro, weight: .semibold))
                    }
                    .font(.system(size: Ink.Size.small, weight: .semibold))
                    .foregroundStyle(Ink.accent)
                }
                .buttonStyle(.plain)
            }
            if endpoint.models.count > 4 {
                HStack(spacing: Ink.Space.s) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: Ink.Size.small))
                        .foregroundStyle(Ink.inkFaint)
                    TextField(L.t("services.searchModels"), text: $searchText)
                        .font(.system(size: Ink.Size.sub))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    if !searchText.isEmpty {
                        Button {
                            searchText = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: Ink.Size.small))
                                .foregroundStyle(Ink.inkFaint)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, Ink.Space.m)
                .padding(.vertical, Ink.Space.s)
                .paperCard()
            }
            LazyVStack(spacing: 0) {
                ForEach(displayedModels, id: \.self) { model in
                    VStack(spacing: 0) {
                        modelRow(endpoint, service: service, listedSet: listedSet, model)
                        Kit.rule(inset: Ink.Space.l)
                    }
                }
                Button {
                    Haptics.light()
                    onManage()
                } label: {
                    RowLabel("plus", tint: Ink.Tile.dai, title: L.t("settings.manageModels"), line: manageLine)
                }
                .buttonStyle(TapStyle())
            }
            .clipShape(RoundedRectangle(cornerRadius: Ink.Radius.card, style: .continuous))
            .paperCard()
            Text(L.t("servicePage.activeModelsNote"))
                .font(.system(size: Ink.Size.small))
                .foregroundStyle(Ink.inkSoft)
                .padding(.horizontal, Ink.Space.xs)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func modelRow(_ endpoint: Endpoint, service: Service?, listedSet: Set<String>?, _ model: String) -> some View {
        let _ = starRevision
        let ref = "\(endpoint.id)/\(model)"
        let starred = StarredModelsStore.isStarred(ref)
        let traits = endpoint.traits(model)
        let isDefault = defaultModelRef == ref
        let gone = listedSet.map { !$0.contains(model) } ?? false
        let custom = endpoint.customName(for: model)
        let title = endpoint.distinguishableDisplayName(for: model)
        let titleFont: Font = Ink.mono(Ink.Size.sub, weight: .semibold)
        return HStack(spacing: 0) {
            Button {
                Haptics.light()
                onEdit(model)
            } label: {
                HStack(alignment: .center, spacing: Ink.Space.m) {
                    ModelIcon(model: model, service: service, size: 32 * UIScale.factor, name: endpoint.name)
                    VStack(alignment: .leading, spacing: Ink.Space.xs / 2) {
                        HStack(spacing: Ink.Space.s) {
                            Text(title).font(titleFont).foregroundStyle(Ink.ink).lineLimit(1)
                            if isDefault {
                                Text(L.t("settings.defaultModelBadge"))
                                    .font(.system(size: Ink.Size.micro, weight: .bold))
                                    .foregroundStyle(Ink.accent)
                                    .overlay(alignment: .bottom) {
                                        Rectangle()
                                            .fill(Ink.accent)
                                            .frame(height: 1.5)
                                            .offset(y: 1)
                                    }
                            }
                        }
                        if custom != nil {
                            Text(model)
                                .font(Ink.mono(Ink.Size.micro))
                                .foregroundStyle(Ink.inkFaint)
                                .lineLimit(1)
                        }
                        TraitChips(traits: traits, corrected: endpoint.corrected(model), positiveOnly: true, minimal: true)
                        if gone {
                            Text(L.t("settings.modelUnavailable")).font(Ink.footnote).foregroundStyle(Ink.warn)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .padding(.leading, Ink.Space.l)
                .padding(.vertical, Ink.Space.m)
                .contentShape(Rectangle())
            }
            .buttonStyle(TapStyle())

            Button {
                Haptics.tick(0.4)
                _ = StarredModelsStore.toggle(ref)
                starRevision &+= 1
            } label: {
                Image(systemName: starred ? "star.fill" : "star")
                    .font(.system(size: Ink.Size.small, weight: .medium))
                    .foregroundStyle(starred ? Ink.warn : Ink.inkFaint)
                    .frame(width: 34, height: 34)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(starred ? L.t("services.unstarModel") : L.t("services.starModel"))

            Kit.chevron
                .padding(.trailing, Ink.Space.l)
        }
        .background(isDefault ? Ink.accentWash.opacity(0.55) : Color.clear)
        .contextMenu {
            if !isDefault {
                Button(L.t("services.setAsDefault"), systemImage: "checkmark.circle") {
                    onSetDefault(model)
                }
            }
            Button(starred ? L.t("services.unstarModel") : L.t("services.starModel"), systemImage: starred ? "star.slash" : "star") {
                _ = StarredModelsStore.toggle(ref)
                starRevision &+= 1
            }
            Button(L.t("actions.removeModel"), systemImage: "minus.circle", role: .destructive) {
                onRemove(model)
            }
        }
    }
}

extension Endpoint {
    /// The style it would have without a choice of its own.
    var thinkingStyleGuess: ThinkingStyle {
        var plain = self
        plain.style = nil
        return plain.thinkingStyle
    }
}

/// 看图 · 思考 · 1M as small tags (or borderless minimal inline traits).
struct TraitChips: View {
    let traits: ModelTraits
    var corrected = false
    var positiveOnly = false
    var minimal = false

    private var windowLabel: String {
        Tokens.short(traits.window)
            .replacingOccurrences(of: ".05M", with: "M")
            .replacingOccurrences(of: ".00M", with: "M")
    }

    var body: some View {
        if minimal {
            minimalRow
        } else {
            pillRow
        }
    }

    private var minimalRow: some View {
        HStack(spacing: Ink.Space.s) {
            if traits.sees {
                minimalItem(L.t("settings.modelVision"), "eye")
            }
            if traits.thinks {
                minimalItem(L.t("settings.modelReasoning"), "sparkles")
            }
            if traits.tools {
                minimalItem(L.t("services.supportsTools"), "wrench")
            }
            Spacer(minLength: Ink.Space.xs)
            Text(windowLabel)
                .font(Ink.mono(Ink.Size.micro))
                .foregroundStyle(Ink.inkSoft)
            if corrected {
                Text(L.t("servicePage.modifiedTag"))
                    .font(.system(size: Ink.Size.micro, weight: .medium))
                    .foregroundStyle(Ink.inkFaint)
            }
        }
    }

    private func minimalItem(_ text: String, _ icon: String) -> some View {
        HStack(spacing: 3) {
            Image(systemName: icon)
                .font(.system(size: Ink.Size.micro, weight: .medium))
            Text(text)
                .font(.system(size: Ink.Size.micro))
        }
        .foregroundStyle(Ink.inkFaint)
    }

    private var pillRow: some View {
        HStack(spacing: Ink.Space.xs) {
            if traits.sees || !positiveOnly {
                tag(traits.sees ? L.t("settings.modelVision") : L.t("servicePage.noVisionTag"), traits.sees ? "eye" : "eye.slash", on: traits.sees)
            }
            if traits.thinks { tag(L.t("settings.modelReasoning"), "brain", on: true) }
            if positiveOnly && traits.tools { tag(L.t("services.supportsTools"), "wrench", on: true) }
            if !positiveOnly && !traits.tools { tag(L.t("servicePage.noToolsTag"), "wrench.and.screwdriver", on: false) }
            tag(windowLabel, "text.alignleft", on: true)
            if corrected { Text(L.t("servicePage.modifiedTag")).font(.system(size: Ink.Size.micro, weight: .medium)).foregroundStyle(Ink.inkFaint) }
        }
    }

    private func tag(_ text: String, _ icon: String, on: Bool) -> some View {
        Label(text, systemImage: icon)
            .labelStyle(.titleAndIcon)
            .font(.system(size: Ink.Size.micro, weight: .medium))
            .foregroundStyle(on ? Ink.inkSoft : Ink.inkFaint)
            .padding(.horizontal, Ink.Space.s)
            .frame(height: 20 * UIScale.factor)
            .background(on ? Ink.mine : Color.clear, in: .capsule)
            .overlay(Capsule().strokeBorder(on ? Color.clear : Ink.rule, lineWidth: 1))
    }
}

/// One model: what it can do (from catalog/API/probe or set by hand), probe verification, and removing from active list.
struct ModelSheet: View {
    @ObservedObject var team: TeamModel
    let endpointId: String
    let model: String
    @Environment(\.dismiss) private var dismiss
    @State private var traits = ModelTraits(sees: false)
    @State private var customName = ""
    @State private var hasLoaded = false
    @State private var removingModel = false
    @State private var note: String?
    @State private var working = false
    @State private var hasLegacyConflict = false

    private static let windows = [32_768, 65_536, 131_072, 200_000, 262_144, 400_000, 1_048_576, 2_097_152]

    private var endpoint: Endpoint? { team.settings.endpoints.first { $0.id == endpointId } }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Ink.Space.xl) {
                    if hasLegacyConflict {
                        legacyConflictCard
                    }
                    nameCard
                    capabilitiesCard
                    probeCard
                    actionsCard
                }
                .padding(.horizontal, Ink.Space.page)
                .padding(.vertical, Ink.Space.l)
            }
            .scrollDismissesKeyboard(.interactively)
            .scrollEdgeEffectStyle(.soft, for: .vertical)
            .background(Ink.paper.ignoresSafeArea())
            .navigationTitle(model)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(L.t("actions.done")) {
                        Haptics.light()
                        commitCustomName()
                        dismiss()
                    }
                }
            }
        }
        .onAppear {
            if let resolution = endpoint?.traitsResolution(model) {
                traits = resolution.traits
                hasLegacyConflict = resolution.hasLegacyConflict
            } else {
                traits = ModelTraits.known(model)
                hasLegacyConflict = false
            }
            customName = endpoint?.customName(for: model) ?? ""
            hasLoaded = true
        }
        .task(id: customName) {
            guard hasLoaded else { return }
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            commitCustomName()
        }
        .onDisappear {
            commitCustomName()
        }
    }

    private func persistTraitsChange(_ next: ModelTraits, markThinksManual: Bool = false) {
        var updated = next
        if markThinksManual {
            updated.thinksSource = .userManual
            hasLegacyConflict = false
        }
        traits = updated
        let baseline = endpoint?.traits(model, ignoringCorrection: true) ?? ModelTraits.known(model)
        let isBaseline = updated.hasSameCapabilities(as: baseline) && updated.thinksSource != .userManual
        team.setTraits(endpointId, model: model, isBaseline ? nil : updated)
    }

    private var legacyConflictCard: some View {
        VStack(alignment: .leading, spacing: Ink.Space.m) {
            Text("旧版本留下的思考能力记录与权威目录不一致。当前运行已优先遵循目录；请确认要跟随目录还是手动覆写。")
                .font(Ink.secondary)
                .foregroundStyle(Ink.ink)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: Ink.Space.s) {
                Button("跟随目录（推荐）") {
                    Haptics.tick(0.5)
                    team.setManualThinkingRule(nil, for: model, in: endpointId)
                    team.setTraits(endpointId, model: model, nil)
                    if let resolution = endpoint?.traitsResolution(model) {
                        traits = resolution.baseline
                    }
                    hasLegacyConflict = false
                }
                .font(.system(size: Ink.Size.small, weight: .semibold))
                .foregroundStyle(Ink.paper)
                .padding(.horizontal, Ink.Space.m)
                .frame(height: 30 * UIScale.factor)
                .background(Ink.accent, in: .capsule)

                Button("保持手动关闭") {
                    Haptics.tick(0.5)
                    team.setManualThinkingRule(nil, for: model, in: endpointId)
                    var manual = endpoint?.overrides?[model] ?? traits
                    manual.thinks = false
                    manual.thinksSource = .userManual
                    manual.levels = nil
                    manual.levelsSource = .userManual
                    traits = manual
                    hasLegacyConflict = false
                    team.setTraits(endpointId, model: model, manual)
                }
                .font(.system(size: Ink.Size.small, weight: .medium))
                .foregroundStyle(Ink.inkSoft)
                .padding(.horizontal, Ink.Space.m)
                .frame(height: 30 * UIScale.factor)
                .background(Ink.mine, in: .capsule)
            }
        }
        .padding(Ink.Space.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Ink.accentWash.opacity(0.6), in: .rect(cornerRadius: Ink.Radius.card, style: .continuous))
    }

    private var nameCard: some View {
        VStack(alignment: .leading, spacing: Ink.Space.s) {
            SectionTitle(L.t("servicePage.customModelName"))
            HStack(spacing: Ink.Space.s) {
                TextField(customNamePlaceholder, text: $customName)
                    .font(.system(size: Ink.Size.body))
                    .foregroundStyle(Ink.ink)
                    .submitLabel(.done)
                    .onSubmit { commitCustomName() }
                if !customName.isEmpty {
                    Button {
                        Haptics.tick(0.4)
                        customName = ""
                        commitCustomName()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: Ink.Size.sub))
                            .foregroundStyle(Ink.inkFaint)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L.t("actions.clear"))
                }
            }
            .padding(.horizontal, Ink.Space.l)
            .frame(minHeight: Kit.rowHeight)
            .paperCard()
            Text(L.t("servicePage.customModelNameNote"))
                .font(.system(size: Ink.Size.small))
                .foregroundStyle(Ink.inkSoft)
                .padding(.horizontal, Ink.Space.l)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var customNamePlaceholder: String {
        "\(Endpoint.shortName(model)) · \(L.t("servicePage.customModelNamePlaceholder"))"
    }

    private func commitCustomName() {
        guard hasLoaded, !removingModel else { return }
        team.setModelName(customName, for: model, in: endpointId)
    }

    private var capabilitiesCard: some View {
        VStack(alignment: .leading, spacing: Ink.Space.s) {
            SectionTitle(L.t("settings.modelCapabilities"))
            VStack(spacing: 0) {
                toggleRow(L.t("settings.modelVision"), isOn: Binding(
                    get: { traits.sees },
                    set: { next in
                        var updated = traits
                        updated.sees = next
                        persistTraitsChange(updated)
                    }
                ))
                Kit.rule(inset: Ink.Space.l)
                toggleRow(L.t("settings.modelTools"), isOn: Binding(
                    get: { traits.tools },
                    set: { next in
                        var updated = traits
                        updated.tools = next
                        persistTraitsChange(updated)
                    }
                ))
                Kit.rule(inset: Ink.Space.l)
                toggleRow(L.t("settings.modelReasoning"), isOn: Binding(
                    get: { traits.thinks },
                    set: { next in
                        var updated = traits
                        updated.thinks = next
                        if !next {
                            team.setManualThinkingRule(nil, for: model, in: endpointId)
                            updated.levels = nil
                            updated.levelsSource = .userManual
                        } else if updated.levels?.isEmpty == true {
                            updated.levels = nil
                            updated.levelsSource = .catalog
                        }
                        persistTraitsChange(updated, markThinksManual: true)
                    }
                ))
                Kit.rule(inset: Ink.Space.l)
                StopRow(
                    title: L.t("settings.modelContextLabel"),
                    value: Binding(
                        get: { traits.window },
                        set: { next in
                            var updated = traits
                            updated.window = next
                            persistTraitsChange(updated)
                        }
                    ),
                    stops: windowChoices.map { Stop(value: $0, name: Tokens.short($0) + " token") }
                )
                .padding(.horizontal, Ink.Space.l)
                .frame(minHeight: Kit.rowHeight)
                if traits.thinks || traits.levels != nil || hasManualThinkingRule {
                    Kit.rule(inset: Ink.Space.l)
                    thinkingLevelsRow
                }
            }
            .paperCard()
            Text(footer)
                .font(.system(size: Ink.Size.small))
                .foregroundStyle(Ink.inkSoft)
                .padding(.horizontal, Ink.Space.l)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func toggleRow(_ title: String, isOn: Binding<Bool>) -> some View {
        Toggle(title, isOn: isOn)
            .font(.system(size: Ink.Size.body))
            .foregroundStyle(Ink.ink)
            .tint(Ink.accent)
            .padding(.horizontal, Ink.Space.l)
            .frame(minHeight: Kit.rowHeight)
    }

    private var hasManualThinkingRule: Bool {
        endpoint?.validatedManualThinkingRule(for: model) != nil
    }

    private var currentThinkingContract: ThinkingRuleResolver.ConfirmedContract? {
        endpoint.map { team.thinkingContract(for: $0, model: model) }
    }

    private var editableThinkingOptions: [ThinkingSelection] {
        guard let endpoint else { return [] }
        if endpoint.kind.supportsThinkingStyleSelection && endpoint.thinkingStyle == .none {
            return []
        }
        var options: [ThinkingSelection] = []
        if endpoint.kind == .anthropic || endpoint.thinkingStyle.canStop || currentThinkingContract?.canExplicitlyDisable == true {
            options.append(.explicitOff)
        }
        var effortSet: Set<String> = []
        if endpoint.kind == .anthropic {
            effortSet.formUnion(["low", "medium", "high", "max"])
        } else if endpoint.thinkingStyle == .effort {
            effortSet.formUnion(["minimal", "low", "medium", "high", "xhigh", "max"])
        } else {
            let styleEfforts = endpoint.thinkingStyle
                .levels(thinks: true)
                .filter { $0 != .auto && $0 != .off }
                .compactMap { ThinkingSelection.fromLegacy($0).effortName }
            effortSet.formUnion(styleEfforts)
        }
        if let offered = currentThinkingContract?.offeredSelections {
            for selection in offered {
                if let name = selection.effortName {
                    effortSet.insert(name)
                }
            }
        }
        let sorted = effortSet.sorted { lhs, rhs in
            let li = ThinkingSelection.effortOrder.firstIndex(of: lhs) ?? Int.max
            let ri = ThinkingSelection.effortOrder.firstIndex(of: rhs) ?? Int.max
            if li != ri { return li < ri }
            return lhs < rhs
        }
        options += sorted.map { .effort($0) }
        return options
    }

    private var thinkingLevelsRow: some View {
        let isCustomized = hasManualThinkingRule || traits.levels != nil
        let activeOffered = currentThinkingContract?.offeredSelections ?? [.inheritDefault]
        let editable = editableThinkingOptions
        return VStack(alignment: .leading, spacing: Ink.Space.s) {
            HStack(alignment: .center, spacing: Ink.Space.m) {
                VStack(alignment: .leading, spacing: Ink.Space.xs / 2) {
                    HStack(spacing: Ink.Space.s) {
                        Text(L.t("settings.thinkingLevels"))
                            .font(.system(size: Ink.Size.body))
                            .foregroundStyle(Ink.ink)
                        Text(isCustomized ? L.t("settings.thinkingLevelsTested") : L.t("settings.thinkingLevelsDefault"))
                            .font(.system(size: Ink.Size.micro, weight: .medium))
                            .foregroundStyle(isCustomized ? Ink.accent : Ink.inkFaint)
                            .padding(.horizontal, Ink.Space.s)
                            .padding(.vertical, Ink.Space.xs / 4)
                            .background(isCustomized ? Ink.accentWash : Ink.mine, in: .capsule)
                    }
                    Text(displayedThinkingLevels)
                        .font(.system(size: Ink.Size.small))
                        .foregroundStyle(Ink.inkSoft)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: Ink.Space.s)
                if isCustomized {
                    Button(L.t("settings.clearTestedLevels")) {
                        Haptics.tick(0.5)
                        team.setManualThinkingRule(nil, for: model, in: endpointId)
                        var updated = traits
                        updated.levels = nil
                        updated.levelsSource = .catalog
                        persistTraitsChange(updated)
                    }
                    .font(.system(size: Ink.Size.small, weight: .semibold))
                    .foregroundStyle(Ink.accent)
                }
            }
            if endpoint?.kind.supportsThinkingStyleSelection == true && endpoint?.thinkingStyle == ThinkingStyle.none {
                Text("当前服务的思考参数格式为「不设置」，请先在服务页选择对应思考格式后再配置档位。")
                    .font(.system(size: Ink.Size.micro))
                    .foregroundStyle(Ink.inkFaint)
                    .fixedSize(horizontal: false, vertical: true)
            } else if endpoint?.contractKey(for: model) != nil, !editable.isEmpty {
                ScrollView(.horizontal) {
                    HStack(spacing: Ink.Space.s) {
                        ForEach(editable, id: \.stableID) { option in
                            let selected = activeOffered.contains(option)
                            Button {
                                Haptics.tick(0.4)
                                toggleEditableThinkingOption(option)
                            } label: {
                                HStack(spacing: Ink.Space.xs) {
                                    Image(systemName: selected ? "checkmark" : "plus")
                                        .font(.system(size: Ink.Size.micro, weight: .semibold))
                                    Text(option.title)
                                        .font(.system(size: Ink.Size.small, weight: selected ? .semibold : .regular))
                                }
                                .foregroundStyle(selected ? Ink.accent : Ink.inkSoft)
                                .padding(.horizontal, Ink.Space.m)
                                .frame(height: 30 * UIScale.factor)
                                .background(selected ? Ink.accentWash : Ink.mine, in: Capsule(style: .continuous))
                                .overlay {
                                    Capsule(style: .continuous)
                                        .strokeBorder(selected ? Ink.accent.opacity(0.35) : Ink.rule, lineWidth: 0.5)
                                }
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(selected ? .isSelected : [])
                        }
                    }
                }
                .scrollIndicators(.hidden)
            }
        }
        .padding(.horizontal, Ink.Space.l)
        .padding(.vertical, Ink.Space.m)
    }

    private func toggleEditableThinkingOption(_ option: ThinkingSelection) {
        guard let endpoint, let key = endpoint.contractKey(for: model) else { return }
        guard !(endpoint.kind.supportsThinkingStyleSelection && endpoint.thinkingStyle == .none) else { return }
        let current = team.thinkingContract(for: endpoint, model: model)
        let allowDisable = endpoint.kind == .anthropic || endpoint.thinkingStyle.canStop || current.canExplicitlyDisable || current.matchResult.entry?.canToggleOff == true
        var canDisable = allowDisable && current.canExplicitlyDisable && current.offeredSelections.contains(.explicitOff)
        var efforts = current.offeredSelections.compactMap(\.effortName)
        switch option {
        case .explicitOff:
            guard allowDisable else { return }
            canDisable.toggle()
        case .effort(let name, _):
            let normalized = name.lowercased()
            if let idx = efforts.firstIndex(of: normalized) {
                efforts.remove(at: idx)
            } else {
                efforts.append(normalized)
            }
        default:
            return
        }
        let sortedEfforts = efforts.sorted { lhs, rhs in
            let li = ThinkingSelection.effortOrder.firstIndex(of: lhs) ?? Int.max
            let ri = ThinkingSelection.effortOrder.firstIndex(of: rhs) ?? Int.max
            if li != ri { return li < ri }
            return lhs < rhs
        }
        let wireStyle: ThinkingStyle? = endpoint.kind.supportsThinkingStyleSelection ? endpoint.thinkingStyle : nil
        let rule = ManualThinkingRule(
            contract: key,
            canDisable: canDisable,
            supportedEfforts: sortedEfforts,
            wireStyle: wireStyle
        )
        team.setManualThinkingRule(rule, for: model, in: endpointId)
        var updated = traits
        updated.thinks = canDisable || !sortedEfforts.isEmpty
        updated.levels = nil
        updated.levelsSource = .catalog
        persistTraitsChange(updated, markThinksManual: true)
    }

    private var displayedThinkingLevels: String {
        guard let endpoint else { return L.t("settings.thinkingLevelsOnlyAuto") }
        let offered = team.thinkingContract(for: endpoint, model: model).offeredSelections
        guard offered.count > 1 else { return L.t("settings.thinkingLevelsOnlyAuto") }
        return offered.map(\.title).joined(separator: " · ")
    }

    private var probeCard: some View {
        VStack(alignment: .leading, spacing: Ink.Space.s) {
            SectionTitle(L.t("settings.modelProbeSection"))
            VStack(spacing: 0) {
                actionRow(working ? L.t("loading.testingModel") : L.t("actions.testModelAll"),
                          symbol: "checklist", tint: Ink.accent, disabled: working) {
                    testAll()
                }
                Kit.rule(inset: Ink.Space.l)
                actionRow(working ? L.t("loading.testingModel") : L.t("actions.testModelOnly"),
                          symbol: "bolt.horizontal", tint: Ink.ink, disabled: working) {
                    testReply()
                }
                if let note {
                    Kit.rule(inset: Ink.Space.l)
                    Text(note)
                        .font(Ink.footnote)
                        .foregroundStyle(Ink.inkSoft)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(Ink.Space.l)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .paperCard()
            Text(L.t("settings.modelProbeNote"))
                .font(.system(size: Ink.Size.small))
                .foregroundStyle(Ink.inkSoft)
                .padding(.horizontal, Ink.Space.l)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var actionsCard: some View {
        VStack(spacing: 0) {
            if endpoint?.corrected(model) == true || hasManualThinkingRule {
                actionRow(L.t("actions.resetModelCapabilities"), symbol: "arrow.uturn.backward", tint: Ink.ink, disabled: false) {
                    Haptics.tick(0.5)
                    team.setManualThinkingRule(nil, for: model, in: endpointId)
                    team.setTraits(endpointId, model: model, nil)
                    traits = endpoint.map { $0.traits(model, ignoringCorrection: true) } ?? ModelTraits.known(model)
                    hasLegacyConflict = false
                }
                Kit.rule(inset: Ink.Space.l)
            }
            actionRow(L.t("actions.removeModel"), symbol: "minus.circle", tint: Ink.stop, disabled: false) {
                removingModel = true
                if let endpoint { team.setModels(endpointId, endpoint.models.filter { $0 != model }) }
                dismiss()
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: Ink.Radius.card, style: .continuous))
        .paperCard()
    }

    private func actionRow(_ title: String, symbol: String, tint: Color, disabled: Bool, run: @escaping () -> Void) -> some View {
        Button {
            Haptics.light()
            run()
        } label: {
            HStack(spacing: Ink.Space.m) {
                Image(systemName: symbol)
                    .font(.system(size: Ink.Size.body, weight: .medium))
                    .foregroundStyle(disabled ? Ink.inkFaint : tint)
                    .frame(width: 24 * UIScale.factor)
                Text(title)
                    .font(.system(size: Ink.Size.body))
                    .foregroundStyle(disabled ? Ink.inkFaint : tint)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, Ink.Space.l)
            .frame(minHeight: Kit.rowHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(TapStyle())
        .disabled(disabled)
    }

    private var windowChoices: [Int] {
        Self.windows.contains(traits.window) ? Self.windows : (Self.windows + [traits.window]).sorted()
    }

    private var capabilitySource: String {
        if endpoint?.corrected(model) == true { return L.t("servicePage.sourceModified") }
        let hasAPIWindow = endpoint?.windows?[model] != nil
        let hasCatalog = ModelsDev.lookup(model, providerKey: endpoint?.officialCatalogProviderKey) != nil
        if hasAPIWindow && hasCatalog { return L.t("servicePage.sourceAPIAndCatalog") }
        if hasAPIWindow { return L.t("servicePage.sourceAPIAndName") }
        if hasCatalog { return L.t("servicePage.sourceCatalog") }
        return L.t("servicePage.sourceName")
    }

    private var footer: String {
        capabilitySource + L.t("servicePage.capabilitiesFooter")
    }

    /// Every ability in one go: answers at all, sees a picture, calls a tool, and observes thinking.
    /// Vision and tool results can update switches; thinking probe is strictly observation-only and never
    /// overwrites catalog/contract `thinks` or `levels`.
    private func testAll() {
        guard let endpoint else { return }
        working = true
        note = L.t("loading.testingModel")
        Task {
            var lines: [String] = []
            let reply = await team.probe(endpoint, model: model)
            lines.append(reply.note)
            guard reply.ok else {
                note = lines.joined(separator: "\n")
                working = false
                return
            }
            let sight = await team.probeSight(endpoint, model: model)
            lines.append(sight.note)
            let tools = await team.probeTools(endpoint, model: model)
            lines.append(tools.note)
            let thinking = await team.probeThinking(endpoint, model: model)
            lines.append(thinking.note)
            var found = traits
            if let sees = sight.sees { found.sees = sees }
            if let calls = tools.calls { found.tools = calls }
            let existingContract = team.thinkingContract(for: endpoint, model: model)
            let hasExistingManualRule = endpoint.validatedManualThinkingRule(for: model) != nil
            let isUnconfirmedRelayOrModel = !existingContract.isConfirmedOfficialOrigin || !existingContract.isKnownContract
            var markThinksManual = false
            if isUnconfirmedRelayOrModel, !hasExistingManualRule, thinking.thinks == true {
                if found.effectiveThinksSource != .userManual || found.thinks {
                    found.thinks = true
                    markThinksManual = true
                }
                let probedEfforts = (thinking.levels ?? [])
                    .filter { $0 != .off && $0 != .auto }
                    .compactMap { ThinkingSelection.fromLegacy($0).effortName }
                if (!probedEfforts.isEmpty || thinking.canDisable),
                   let key = endpoint.contractKey(for: model) {
                    let wireStyle: ThinkingStyle? = endpoint.kind.supportsThinkingStyleSelection
                        ? (thinking.matchedWireStyle ?? endpoint.thinkingStyle)
                        : nil
                    let wireStyleIsDisabled: Bool = {
                        if let wireStyle, wireStyle == ThinkingStyle.none { return true }
                        return false
                    }()
                    if !wireStyleIsDisabled {
                        let effectiveEfforts = TeamModel.resolvedProbedEfforts(
                            probed: probedEfforts,
                            existingContract: existingContract,
                            wireStyle: wireStyle,
                            model: model
                        )
                        let rule = ManualThinkingRule(
                            contract: key,
                            canDisable: thinking.canDisable,
                            supportedEfforts: effectiveEfforts,
                            wireStyle: wireStyle
                        )
                        team.setManualThinkingRule(rule, for: model, in: endpointId)
                        if thinking.canDisable {
                            let styleNote = wireStyle.map { "（\($0.title)）" } ?? ""
                            lines.append("已按实测结果自动解锁「关闭」及可用思考档位\(styleNote)。")
                        } else {
                            lines.append("已按实测结果更新本模型思考档位（实测暂未证实支持关闭思考）。")
                        }
                    }
                }
            }
            if found != traits || markThinksManual {
                persistTraitsChange(found, markThinksManual: markThinksManual)
            }
            note = lines.joined(separator: "\n")
            working = false
        }
    }

    private func testReply() {
        guard let endpoint else { return }
        working = true
        note = nil
        Task {
            note = await team.probe(endpoint, model: model).note
            working = false
        }
    }
}

extension TeamModel {
    /// Collects visible text and reasoning character count from a single model stream.
    nonisolated static func collectProbeStream(
        _ stream: AsyncThrowingStream<StreamEvent, Error>
    ) async throws -> (text: String, reasoningChars: Int) {
        var text = ""
        var reasoningChars = 0
        for try await event in stream {
            switch event {
            case .text(let piece):
                text += piece
            case .reasoning(let piece):
                reasoningChars += piece.count
            default:
                break
            }
        }
        return (text.trimmingCharacters(in: .whitespacesAndNewlines), reasoningChars)
    }

    /// Formats a connectivity probe result; rejects empty or thinking-only streams without visible text.
    nonisolated static func formatProbeOutcome(
        model: String,
        text: String,
        reasoningChars: Int,
        elapsed: TimeInterval
    ) -> (ok: Bool, note: String) {
        guard !text.isEmpty else {
            if reasoningChars > 0 {
                return (false, "不通：\(model) 只返回了思考过程（\(reasoningChars) 字），没有收到正文回复。")
            }
            return (false, "不通：\(model) 返回了空内容，未收到正文回复。")
        }
        return (true, "通了：\(model)，\(String(format: "%.1f", elapsed)) 秒，回了「\(text.prefix(8))」。")
    }

    /// Asks one model once and returns both visible text and reasoning length. Uses `preferLowLatency`
    /// intent so forced-thinking or unconfirmed relays omit questionable thinking parameters cleanly.
    func quickAskDetailed(_ endpoint: Endpoint, model: String, _ message: Message) async throws -> (text: String, reasoningChars: Int) {
        if let disabledReason = endpoint.disabledProtocolReason {
            throw TeamError(message: disabledReason)
        }
        guard let key = await readAPIKey(for: endpoint), !key.isEmpty else { throw TeamError(message: "\(endpoint.name) 还没有密钥。") }
        let provider = endpoint.provider(key: key)
        let contract = thinkingContract(for: endpoint, model: model)
        let initialThinking: Thinking = (contract.isKnownContract && contract.canExplicitlyDisable) ? .off : .auto
        func once(_ thinking: Thinking) async throws -> (text: String, reasoningChars: Int) {
            let request = ModelRequest(model: model, system: "", messages: [message], outputLimit: 400, thinking: thinking)
            return try await Self.collectProbeStream(provider.stream(request))
        }
        do {
            return try await once(initialThinking)
        } catch let failure as ProviderError where initialThinking != .auto && (failure.status == 400 || failure.status == 422) {
            return try await once(.auto)
        }
    }

    /// Asks one model once and returns its visible answer text.
    func quickAsk(_ endpoint: Endpoint, model: String, _ message: Message) async throws -> String {
        try await quickAskDetailed(endpoint, model: model, message).text
    }

    /// Does the key, address and model work: measures TTFT, total duration, and classified errors via `EndpointProbe`.
    func probe(_ endpoint: Endpoint, model: String) async -> (ok: Bool, note: String) {
        guard let key = await readAPIKey(for: endpoint), !key.isEmpty else {
            return (false, "不通：没有密钥。")
        }
        let outcome = await EndpointProbe.run(endpoint: endpoint, model: model, apiKey: key)
        return (outcome.ok, outcome.note)
    }

    /// Offers one tool and asks for something only it can give. `calls` is nil when the test itself failed.
    func probeTools(_ endpoint: Endpoint, model: String) async -> (calls: Bool?, note: String) {
        guard let key = await readAPIKey(for: endpoint), !key.isEmpty else { return (nil, "没试工具：没有密钥。") }
        let tool = ToolSpec(name: "lucky_number", description: "返回今天的幸运数字。用户问幸运数字时必须调用它。",
                            parameters: .object(["type": .string("object"), "properties": .object([:])]))
        let request = ModelRequest(model: model, system: "", messages: [.user("今天的幸运数字是多少？请调用工具查。")],
                                   tools: [tool], outputLimit: 200, thinking: .auto)
        do {
            for try await event in endpoint.provider(key: key).stream(request) {
                if case .toolCallStart = event { return (true, "会用工具：给它一个工具，它主动调用了。") }
            }
            return (false, "好像不会用工具：给了工具，它直接回答了。已标成不会用工具。")
        } catch let failure as ProviderError where failure.status == 400 || failure.status == 422 {
            return (false, "服务不收工具：\(failure.message.prefix(80))。已标成不会用工具。")
        } catch {
            return (nil, "工具没试成：\(Explain.model(error, service: endpoint.name).displayTitle)")
        }
    }

    /// Ordered mainstream disable-thinking wire styles to probe for an OpenAI-family endpoint/model.
    nonisolated static func candidateDisableStyles(for endpoint: Endpoint, model: String) -> [ThinkingStyle] {
        guard endpoint.kind.isOpenAIFamily else { return [] }
        let configured = endpoint.thinkingStyle
        if configured == ThinkingStyle.none { return [] }
        let lower = model.lowercased()
        var ordered: [ThinkingStyle] = []
        func appendIfStoppable(_ s: ThinkingStyle) {
            guard s != ThinkingStyle.none, s.canStop, !ordered.contains(s) else { return }
            ordered.append(s)
        }
        appendIfStoppable(configured)
        if configured == .openrouter {
            appendIfStoppable(.effort)
            return ordered
        }
        if lower.contains("deepseek") {
            appendIfStoppable(.deepseek)
            appendIfStoppable(.effort)
            appendIfStoppable(.qwen)
        } else if lower.contains("glm") {
            appendIfStoppable(.glm)
            appendIfStoppable(.effort)
            appendIfStoppable(.qwen)
        } else if lower.contains("doubao") || lower.contains("seed") {
            appendIfStoppable(.doubao)
            appendIfStoppable(.effort)
        } else if lower.contains("qwen") || lower.contains("qwq") {
            appendIfStoppable(.qwen)
            appendIfStoppable(.effort)
            appendIfStoppable(.deepseek)
        } else {
            appendIfStoppable(.effort)
            appendIfStoppable(.deepseek)
            appendIfStoppable(.qwen)
        }
        return ordered
    }

    /// Whether the chat's active model can be differentially probed to auto-unlock 「关闭」 thinking.
    func canProbeThinkingDisable(in key: String, roomId: String?, fallback bot: BotInfo) -> Bool {
        if roomId != nil && options(key).model == nil { return false }
        let speaker = roomId != nil ? (alwaysOnTurn(key).bot ?? bot) : bot
        guard let current = current(key, bot: speaker),
              current.endpoint.isActiveProtocol,
              current.endpoint.contractKey(for: current.model) != nil else { return false }
        let contract = thinkingContract(for: current.endpoint, model: current.model)
        if contract.canExplicitlyDisable || contract.offeredSelections.contains(.explicitOff) {
            return false
        }
        // Do not offer probe on confirmed official models that explicitly cannot disable thinking.
        if contract.isKnownContract {
            return false
        }
        if current.endpoint.kind.supportsThinkingStyleSelection && current.endpoint.thinkingStyle == ThinkingStyle.none {
            return false
        }
        return contract.supportsThinking || contract.offeredSelections.count > 1
    }

    /// Fast differential probe triggered from the thinking slider: verifies thinking emits reasoning on a
    /// thinking level and 0 reasoning characters with valid visible text on `.explicitOff`, trying mainstream
    /// disable wire formats on OpenAI-compatible relays and saving `ManualThinkingRule` automatically.
    func probeDisableThinking(in key: String, roomId: String?, fallback bot: BotInfo) async -> (unlocked: Bool, note: String) {
        let speaker = roomId != nil ? (alwaysOnTurn(key).bot ?? bot) : bot
        guard let current = current(key, bot: speaker),
              current.endpoint.isActiveProtocol,
              let contractKey = current.endpoint.contractKey(for: current.model),
              let apiKey = await readAPIKey(for: current.endpoint), !apiKey.isEmpty else {
            return (false, "当前模型缺少可用密钥或协议未启用，无法检测。")
        }
        let endpoint = current.endpoint
        let model = current.model
        let provider = endpoint.provider(key: apiKey)

        func runCheck(level: Thinking, wireStyle: ThinkingStyle?) async -> (chars: Int, textChars: Int, refused: Bool, failed: Bool) {
            let selection = ThinkingSelection.fromLegacy(level)
            var bodyFields: [String: ThinkingWireValue]? = nil
            if endpoint.kind.isOpenAIFamily, level != .auto {
                let probeRule = ManualThinkingRule(
                    contract: contractKey,
                    canDisable: level == .off,
                    supportedEfforts: selection.effortName.map { [$0] } ?? [],
                    wireStyle: wireStyle
                )
                let probeContract = ThinkingRuleResolver.contract(for: contractKey, style: wireStyle, manualRule: probeRule)
                let resolved = ThinkingRuleResolver.resolve(selection: selection, contract: probeContract, style: wireStyle)
                bodyFields = resolved.bodyFields
            }
            let req = ModelRequest(
                model: model,
                system: "",
                messages: [.user("17 × 23 等于多少？只回答数字。")],
                outputLimit: 1200,
                thinking: level,
                thinkingBodyFields: bodyFields
            )
            do {
                let collected = try await Self.collectProbeStream(provider.stream(req))
                if collected.text.isEmpty && collected.reasoningChars == 0 {
                    return (0, 0, false, true)
                }
                return (collected.reasoningChars, collected.text.count, false, false)
            } catch let failure as ProviderError where failure.status == 400 || failure.status == 422 {
                return (0, 0, true, false)
            } catch {
                return (0, 0, false, true)
            }
        }

        // Step 1: Confirm baseline reasoning output exists on a thinking call.
        let primaryStyle: ThinkingStyle? = endpoint.kind.supportsThinkingStyleSelection ? endpoint.thinkingStyle : nil
        var control = await runCheck(level: .high, wireStyle: primaryStyle)
        if control.refused || control.failed || control.chars == 0 {
            let fallbackControl = await runCheck(level: .auto, wireStyle: primaryStyle)
            if fallbackControl.chars > control.chars || (control.failed && !fallbackControl.failed) {
                control = fallbackControl
            }
        }
        if control.failed && control.textChars == 0 && control.chars == 0 {
            return (false, "检测失败：接口暂时连不上或返回空内容。")
        }
        guard control.chars > 0 else {
            return (false, "实测未收到思考内容，暂无法判断是否支持关闭思考。")
        }

        // Step 2: Test disable protocols in priority order.
        let candidates: [ThinkingStyle?] = endpoint.kind.isOpenAIFamily
            ? Self.candidateDisableStyles(for: endpoint, model: model).map { Optional($0) }
            : [nil]
        var matchedStyle: ThinkingStyle? = nil
        var verified = false
        var minResidualReasoning: Int? = nil
        var allRefused = true

        for candidate in candidates {
            let offResult = await runCheck(level: .off, wireStyle: candidate)
            if !offResult.refused { allRefused = false }
            if !offResult.refused && !offResult.failed && offResult.textChars > 0 {
                if offResult.chars == 0 {
                    matchedStyle = candidate
                    verified = true
                    break
                } else {
                    minResidualReasoning = min(minResidualReasoning ?? offResult.chars, offResult.chars)
                }
            }
        }

        guard verified else {
            if let residual = minResidualReasoning {
                return (false, "已实测：发送关闭参数后仍输出思考（约 \(residual) 字），该端点暂不支持关闭。")
            }
            if allRefused {
                return (false, "已实测：该端点拒绝了关闭思考参数，暂不支持「关闭」档。")
            }
            return (false, "未验证成功：未能确认该端点支持关闭思考。")
        }

        let existingContract = thinkingContract(for: endpoint, model: model)
        let savedWireStyle: ThinkingStyle? = endpoint.kind.supportsThinkingStyleSelection ? matchedStyle : nil
        let efforts = Self.resolvedProbedEfforts(
            probed: [],
            existingContract: existingContract,
            wireStyle: savedWireStyle,
            model: model
        )
        let rule = ManualThinkingRule(
            contract: contractKey,
            canDisable: true,
            supportedEfforts: efforts,
            wireStyle: savedWireStyle
        )
        setManualThinkingRule(rule, for: model, in: endpoint.id)
        let protoNote = matchedStyle.map { "（\($0.title)）" } ?? ""
        return (true, "实测通过\(protoNote)，已解锁「关闭」档并永久记住。")
    }

    /// Computes clean, wire-accurate effort levels when saving a probed `ManualThinkingRule`,
    /// preserving catalog-known effort ladders (e.g. DeepSeek Flash's `low / high / max`) instead of
    /// letting permissive relays that ignore `"medium"` pollute the slider with a duplicate stop.
    nonisolated static func resolvedProbedEfforts(
        probed: [String],
        existingContract: ThinkingRuleResolver.ConfirmedContract,
        wireStyle: ThinkingStyle?,
        model: String
    ) -> [String] {
        let bareLower = ModelsDevCatalogSnapshot.canonicalModelID(from: model)
        let isDeepSeek = wireStyle == .deepseek
            || bareLower.hasPrefix("deepseek")
            || bareLower == "ds-flash"
        let catalogEfforts = (existingContract.matchResult.entry?.supportedEfforts ?? [])
            .map { $0.lowercased() }
            .filter { !$0.isEmpty && $0 != "none" }
        var raw: [String]
        if !catalogEfforts.isEmpty {
            if !probed.isEmpty {
                let probedSet = Set(probed.map { $0.lowercased() })
                let confirmed = catalogEfforts.filter { probedSet.contains($0) }
                raw = confirmed.isEmpty ? catalogEfforts : confirmed
            } else {
                raw = catalogEfforts
            }
        } else if !probed.isEmpty {
            raw = probed
        } else {
            let offered = existingContract.offeredSelections.compactMap(\.effortName)
            if !offered.isEmpty {
                raw = offered
            } else if let wireStyle, wireStyle != ThinkingStyle.none {
                raw = wireStyle.levels(thinks: true)
                    .filter { $0 != .auto && $0 != .off }
                    .compactMap { ThinkingSelection.fromLegacy($0).effortName }
            } else {
                raw = isDeepSeek ? ["low", "high", "max"] : ["low", "medium", "high", "max"]
            }
        }
        if isDeepSeek {
            raw = raw.map { val in
                let lower = val.lowercased()
                return (lower == "medium" || lower == "xhigh") ? "high" : lower
            }
        }
        var seen: Set<String> = []
        let unique = raw.map { $0.lowercased() }.filter { !$0.isEmpty && $0 != "none" && seen.insert($0).inserted }
        return unique.sorted { lhs, rhs in
            let li = ThinkingSelection.effortOrder.firstIndex(of: lhs) ?? Int.max
            let ri = ThinkingSelection.effortOrder.firstIndex(of: rhs) ?? Int.max
            if li != ri { return li < ri }
            return lhs < rhs
        }
    }

    /// Probes thinking using the same wire-field compilation path as real chat turns.
    /// Verifies differential off behavior (control reasoning > 0 and off reasoning == 0 with visible text)
    /// across candidate disable wire styles so relays that genuinely support disabling thinking unlock 「关闭」.
    func probeThinking(_ endpoint: Endpoint, model: String) async -> (thinks: Bool?, note: String, levels: [Thinking]?, canDisable: Bool, matchedWireStyle: ThinkingStyle?) {
        guard endpoint.isActiveProtocol, let key = await readAPIKey(for: endpoint), !key.isEmpty else {
            return (nil, "没试思考：没有密钥或协议未启用。", nil, false, nil)
        }
        let provider = endpoint.provider(key: key)
        let style: ThinkingStyle? = endpoint.kind.supportsThinkingStyleSelection ? endpoint.thinkingStyle : nil
        let contractKey = endpoint.contractKey(for: model) ?? EndpointContractKey(
            origin: endpoint.baseURL,
            protocolKind: endpoint.kind.rawValue,
            route: endpoint.kind.defaultRoutePath,
            modelID: model
        )
        func thought(_ level: Thinking, wireStyle: ThinkingStyle?) async -> (chars: Int, textChars: Int, refused: Bool, failed: Bool) {
            let selection = ThinkingSelection.fromLegacy(level)
            var bodyFields: [String: ThinkingWireValue]? = nil
            if endpoint.kind.isOpenAIFamily, level != .auto {
                let probeRule = ManualThinkingRule(
                    contract: contractKey,
                    canDisable: level == .off,
                    supportedEfforts: selection.effortName.map { [$0] } ?? [],
                    wireStyle: wireStyle
                )
                let probeContract = ThinkingRuleResolver.contract(for: contractKey, style: wireStyle, manualRule: probeRule)
                let resolved = ThinkingRuleResolver.resolve(selection: selection, contract: probeContract, style: wireStyle)
                bodyFields = resolved.bodyFields
            }
            let request = ModelRequest(
                model: model,
                system: "",
                messages: [.user("17 × 23 等于多少？只回答数字。")],
                outputLimit: 2000,
                thinking: level,
                thinkingBodyFields: bodyFields
            )
            do {
                let collected = try await Self.collectProbeStream(provider.stream(request))
                if collected.text.isEmpty && collected.reasoningChars == 0 {
                    return (0, 0, false, true)
                }
                return (collected.reasoningChars, collected.text.count, false, false)
            } catch let failure as ProviderError where failure.status == 400 || failure.status == 422 {
                return (0, 0, true, false)
            } catch {
                return (0, 0, false, true)
            }
        }
        let existingForProbe = thinkingContract(for: endpoint, model: model)
        let catalogLegacyEfforts: [Thinking] = (existingForProbe.matchResult.entry?.supportedEfforts ?? [])
            .compactMap { ThinkingSelection.effort($0).legacyMirror }
        let bareProbeModel = ModelsDevCatalogSnapshot.canonicalModelID(from: model)
        let isDeepSeekProbe = bareProbeModel.hasPrefix("deepseek") || bareProbeModel == "ds-flash"
        let styleCandidates: [Thinking]
        if endpoint.kind.supportsThinkingStyleSelection && endpoint.thinkingStyle == ThinkingStyle.none {
            styleCandidates = []
        } else if !catalogLegacyEfforts.isEmpty {
            let canTryOff = !endpoint.kind.supportsThinkingStyleSelection || endpoint.thinkingStyle.canStop
            styleCandidates = (canTryOff ? [.off] : []) + catalogLegacyEfforts
        } else if isDeepSeekProbe {
            styleCandidates = [.off, .low, .high, .max]
        } else if endpoint.kind.supportsThinkingStyleSelection {
            styleCandidates = endpoint.thinkingStyle.levels(thinks: true).filter { $0 != .auto }
        } else {
            styleCandidates = [.off, .low, .medium, .high, .max]
        }
        if styleCandidates.isEmpty {
            let autoRun = await thought(.auto, wireStyle: style)
            if autoRun.failed { return (nil, "思考观察未完成：连不上或返回空内容。", nil, false, nil) }
            if autoRun.chars > 0 { return (true, "观察到思考输出（仅作参考，未改写目录规则）。", nil, false, nil) }
            return (false, "未观察到思考输出（仅作参考，未改写目录规则）。", nil, false, nil)
        }
        let tried = styleCandidates
        var results: [Thinking: (chars: Int, textChars: Int, refused: Bool, failed: Bool)] = [:]
        for level in tried { results[level] = await thought(level, wireStyle: style) }
        if results.values.allSatisfy({ $0.failed }) { return (nil, "思考观察未完成：连不上或返回空内容。", nil, false, nil) }
        let taken = tried.filter {
            guard let r = results[$0] else { return false }
            return !r.refused && !r.failed && r.textChars > 0
        }
        let refused = tried.filter { results[$0]?.refused == true }
        let anyThought = tried.contains {
            guard let r = results[$0] else { return false }
            return !r.refused && !r.failed && r.chars > 0
        }
        let deep = taken.filter { $0 != .off }.map { results[$0]?.chars ?? 0 }.max() ?? 0
        var off = results[.off].map { ($0.refused || $0.failed || $0.textChars == 0) ? -1 : $0.chars } ?? -1
        var matchedStyle: ThinkingStyle? = style
        var offVerified = (off == 0 && deep > 0)

        // If primary wire style didn't cleanly disable thinking on an OpenAI-family relay, try alternate disable formats.
        if anyThought && deep > 0 && !offVerified && endpoint.kind.isOpenAIFamily {
            for altStyle in Self.candidateDisableStyles(for: endpoint, model: model) where altStyle != style {
                let altOff = await thought(.off, wireStyle: altStyle)
                if !altOff.refused && !altOff.failed && altOff.textChars > 0 && altOff.chars == 0 {
                    off = 0
                    offVerified = true
                    matchedStyle = altStyle
                    break
                }
            }
        }

        var words: [String] = []
        if !anyThought {
            words.append(refused.count == tried.count ? "本次观察未接受思考参数" : "本次观察未返回思考文本")
            words.append("（目录与手动规则保持不变）。")
            return (false, words.joined(), nil, false, nil)
        }
        let observedEfforts = taken.filter { $0 != .off }
        if !taken.isEmpty {
            words.append("本次接口接受并正常回复：" + taken.map(\.title).joined(separator: "、") + "。")
        }
        if !refused.isEmpty { words.append("拒绝：" + refused.map(\.title).joined(separator: "、") + "。") }
        if offVerified {
            let protoTag = (matchedStyle != style ? matchedStyle.map { "（自动匹配 \($0.title)）" } : nil) ?? ""
            words.append("「关闭」正常回复且返回 0 字思考\(protoTag)。")
        } else if off > 0 && deep > off * 2 {
            words.append("「关闭」仍有少量思考（\(off) 字，高档 \(deep) 字）。")
        } else if off > 0 {
            words.append("各档思考字数接近（约 \(deep) 字）。")
        }
        return (true, "观察到思考。" + words.joined(), observedEfforts.isEmpty ? nil : observedEfforts, offVerified, matchedStyle)
    }

    /// Shows the model a red square and asks its colour. `sees` is nil when the test itself failed.
    func probeSight(_ endpoint: Endpoint, model: String) async -> (sees: Bool?, note: String) {
        let size = CGSize(width: 64, height: 64)
        let data = UIGraphicsImageRenderer(size: size).jpegData(withCompressionQuality: 0.9) { context in
            Ink.Artwork.badgeRed.setFill()
            context.fill(CGRect(origin: .zero, size: size))
        }
        do {
            let answer = try await quickAsk(endpoint, model: model, .user("这张图是什么颜色？只回答颜色。", images: [ImagePart(data: data)]))
            let said = answer.lowercased()
            if said.contains("红") || said.contains("red") {
                return (true, "能看图：给它一张红色的图，它答「\(answer.prefix(12))」。已标成能看图。")
            }
            return (false, "好像看不到：它答「\(answer.prefix(30))」。已标成不能看图，发来的照片会换成编号。")
        } catch let failure as ProviderError where failure.status == 400 || failure.status == 422 {
            return (false, "服务不收图片：\(failure.message.prefix(80))。已标成不能看图。")
        } catch {
            return (nil, "没试成：\(Explain.model(error, service: endpoint.name).displayTitle)")
        }
    }
}

/// The models in use, by service, for a menu: each with what it can do under its name.
struct ModelChoices: View {
    @ObservedObject var team: TeamModel
    let current: String?
    let pick: (String) -> Void

    static func selectableEndpoints(in endpoints: [Endpoint], defaults: UserDefaults = .standard) -> [Endpoint] {
        endpoints.filter { $0.isActiveProtocol && !ServiceExtras.isPaused($0.id, defaults: defaults) && !$0.models.isEmpty }
    }

    var body: some View {
        let starred = StarredModelsStore.starred(in: team)
        if !starred.isEmpty {
            Section(L.t("services.starredModels")) {
                ForEach(starred, id: \.self) { ref in
                    if let resolved = team.resolveActive(ref) {
                        modelButton(resolved.endpoint, model: resolved.model)
                    }
                }
            }
        }
        let recent = RecentModelsStore.recent(in: team)
        if !recent.isEmpty {
            Section(L.t("services.recentModels")) {
                ForEach(recent, id: \.self) { ref in
                    if let resolved = team.resolveActive(ref) {
                        modelButton(resolved.endpoint, model: resolved.model)
                    }
                }
            }
        }
        ForEach(Self.selectableEndpoints(in: team.settings.endpoints)) { endpoint in
            Section(endpoint.name) {
                ForEach(endpoint.models, id: \.self) { model in
                    modelButton(endpoint, model: model)
                }
            }
        }
    }

    private func modelButton(_ endpoint: Endpoint, model: String) -> some View {
        let ref = "\(endpoint.id)/\(model)"
        return Button {
            RecentModelsStore.record(ref, in: team)
            pick(ref)
        } label: {
            let title = endpoint.distinguishableDisplayName(for: model)
            if current == ref {
                Label(title, systemImage: "checkmark")
            } else {
                Text(title)
            }
            Text(endpoint.traits(model).summary)
        }
    }
}

private struct ServiceHeaderEditor: View {
    let endpointID: String

    @State private var expanded = false
    @State private var headers: [String: String] = [:]
    @State private var name = ""
    @State private var value = ""
    @State private var rejected = false

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: Ink.Space.m) {
                Text(L.t("services.headersNote")).font(Ink.footnote).foregroundStyle(Ink.inkSoft)
                ForEach(headers.keys.sorted(), id: \.self) { field in
                    HStack {
                        Button {
                            name = field
                            value = headers[field] ?? ""
                            rejected = false
                        } label: {
                            VStack(alignment: .leading, spacing: Ink.Space.xs) {
                                Text(field).font(Ink.mono(Ink.Size.sub)).foregroundStyle(Ink.ink)
                                Text(headers[field] ?? "").font(Ink.footnote).foregroundStyle(Ink.inkSoft)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .buttonStyle(.plain)
                        Button(role: .destructive) {
                            headers.removeValue(forKey: field)
                            ServiceExtras.setCustomHeaders(headers, for: endpointID)
                            if name.caseInsensitiveCompare(field) == .orderedSame { clearDraft() }
                        } label: {
                            Image(systemName: "minus.circle")
                        }
                        .accessibilityLabel(L.format("services.removeHeader", field))
                    }
                }
                TextField(L.t("services.headerName"), text: $name)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .paperField()
                TextField(L.t("services.headerValue"), text: $value)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .paperField()
                if rejected {
                    Text(L.t("services.headerRejected")).font(Ink.footnote).foregroundStyle(Ink.stop)
                }
                Button(L.t("actions.save"), action: save)
                    .buttonStyle(WideButtonStyle(filled: false))
                    .disabled(name.isEmpty)
            }
            .padding(.top, Ink.Space.m)
        } label: {
            Text(L.t("services.headers")).font(Ink.label).foregroundStyle(Ink.ink)
        }
        .tint(Ink.accent)
        .onAppear { headers = ServiceExtras.customHeaders(endpointID) }
    }

    private func save() {
        let field = name.trimmingCharacters(in: .whitespaces)
        guard ServiceExtras.permitsHeader(field, value: value) else {
            rejected = true
            return
        }
        if let old = headers.keys.first(where: { $0.caseInsensitiveCompare(field) == .orderedSame }) {
            headers.removeValue(forKey: old)
        }
        headers[field] = value
        ServiceExtras.setCustomHeaders(headers, for: endpointID)
        clearDraft()
    }

    private func clearDraft() {
        name = ""
        value = ""
        rejected = false
    }
}

private struct ServiceExtraBodyEditor: View {
    let endpointID: String

    @State private var expanded = false
    @State private var draft = ""
    @State private var savedNotice: String?

    private var report: ExtraBodySanitizer.ParseReport {
        ExtraBodySanitizer.parseJSONObject(draft)
    }

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: Ink.Space.m) {
                Text(L.t("services.extraBodyNote"))
                    .font(Ink.footnote)
                    .foregroundStyle(Ink.inkSoft)
                    .fixedSize(horizontal: false, vertical: true)
                TextEditor(text: $draft)
                    .font(Ink.mono(Ink.Size.small))
                    .foregroundStyle(Ink.ink)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .scrollContentBackground(.hidden)
                    .frame(minHeight: 96)
                    .padding(Ink.Space.s)
                    .background(Ink.paper, in: .rect(cornerRadius: Ink.Radius.small, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: Ink.Radius.small, style: .continuous)
                            .strokeBorder(Ink.rule, lineWidth: 0.5)
                    }
                if let err = report.errorMessage {
                    Text(err)
                        .font(Ink.footnote)
                        .foregroundStyle(Ink.stop)
                } else if !report.strippedKeys.isEmpty {
                    Text("已自动过滤受保护字段：\(report.strippedKeys.joined(separator: "、"))")
                        .font(Ink.footnote)
                        .foregroundStyle(Ink.warn)
                }
                if let savedNotice {
                    Text(savedNotice)
                        .font(Ink.footnote)
                        .foregroundStyle(Ink.ok)
                }
                HStack(spacing: Ink.Space.s) {
                    Button(L.t("actions.save")) {
                        Haptics.light()
                        ServiceExtras.setExtraBodyJSON(draft, for: endpointID)
                        savedNotice = draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            ? "已清空 Extra Body。"
                            : "已保存（生效字段：\(report.accepted.count) 项）。"
                    }
                    .buttonStyle(WideButtonStyle(filled: false))
                    .disabled(!report.isValid)

                    if !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Button(L.t("actions.clear"), role: .destructive) {
                            Haptics.tick(0.4)
                            draft = ""
                            ServiceExtras.setExtraBodyJSON("", for: endpointID)
                            savedNotice = "已清空 Extra Body。"
                        }
                        .font(.system(size: Ink.Size.sub, weight: .medium))
                        .padding(.horizontal, Ink.Space.m)
                    }
                }
            }
            .padding(.top, Ink.Space.m)
        } label: {
            Text(L.t("services.extraBody")).font(Ink.label).foregroundStyle(Ink.ink)
        }
        .tint(Ink.accent)
        .onAppear {
            draft = ServiceExtras.extraBodyJSON(endpointID)
            savedNotice = nil
        }
        .onChange(of: draft) { _, _ in
            savedNotice = nil
        }
    }
}
