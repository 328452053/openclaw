#if os(iOS)
import SwiftUI
import UIKit

struct ChatModelPickerSheet: View {
    static let listTopMargin: CGFloat = 9
    let viewModel: OpenClawChatViewModel
    let onClose: () -> Void
    @State private var path: [ChatModelPickerRoute]
    @State private var accounts = ChatModelAccountsOwner()
    @State private var expanded = false
    @State private var initialHeight: CGFloat?
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @ScaledMetric(relativeTo: .body) private var rowHeight: CGFloat = 44

    init(viewModel: OpenClawChatViewModel, opensAccounts: Bool, onClose: @escaping () -> Void) {
        self.viewModel = viewModel
        self.onClose = onClose
        self._path = State(initialValue: opensAccounts ? [.accounts] : [])
    }

    var body: some View {
        let catalog = self.viewModel.modelPickerCatalog(recentOrder: [])
        let height = self.initialHeight ?? self.restingHeight(catalog)
        let compact = PresentationDetent.height(height)
        let requiresLarge = self.typeSize.isAccessibilitySize || self.verticalSizeClass == .compact || !self.path
            .isEmpty
        NavigationStack(path: self.$path) {
            ChatModelBrowser(viewModel: self.viewModel, catalog: catalog, path: self.$path)
                .navigationTitle(Text("Model"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar(.hidden, for: .navigationBar)
                .navigationDestination(for: ChatModelPickerRoute.self) { route in
                    switch route {
                    case .accounts:
                        ChatModelAccountsPage(owner: self.accounts, viewModel: self.viewModel)
                    case let .account(accountID):
                        ChatModelAccountPage(
                            owner: self.accounts,
                            viewModel: self.viewModel,
                            accountID: accountID,
                            onNeedsRoom: {})
                    }
                }
                .accessibilityAction(.escape, self.onClose)
        }
        .tint(.primary)
        .accessibilityIdentifier("chat-model-picker")
        .onAppear { self.initialHeight = height }
        .presentationDetents(requiresLarge ? [.large] : [compact, .large], selection: Binding(
            get: { requiresLarge || self.expanded ? .large : compact },
            set: { if !requiresLarge { self.expanded = $0 == .large } }))
        .presentationDragIndicator(.visible)
        .presentationContentInteraction(.scrolls)
        .presentationBackground(Color(uiColor: .systemGroupedBackground))
        .task {
            await self.viewModel.presentationModelCatalogRead(session: self.viewModel.currentSessionSnapshot()).value
        }
        .onChange(of: self.path) { previous, current in
            guard let route = previous.last, case .account = route, !current.contains(route),
                  case let .ready(model) = self.accounts.phase
            else { return }
            Task { await model.cancel() }
        }
        .onDisappear { Task { await self.accounts.close() } }
    }

    private func restingHeight(_ catalog: ChatModelPickerCatalog) -> CGFloat {
        let count = catalog.favorites.isEmpty
            ? catalog.providers.reduce(0) { $0 + $1.models.count } : catalog.favorites.count
        let loading = count == 0 && self.viewModel.modelCatalogIssue == nil
        let rows = loading ? 5 : min(5, max(2, count))
        let footer: CGFloat = self.viewModel.showsThinkingPicker || loading ? 104 :
            (self.viewModel.selectedModelSupportsFastMode ? 52 : 0)
        let line = catalog.favorites.isEmpty && !loading ? max(50, self.rowHeight) : max(44, self.rowHeight)
        return 76 + CGFloat(rows) * line + footer
    }
}

extension View {
    @ViewBuilder fileprivate func pickerGlass(search: Namespace.ID? = nil, interactive: Bool = false) -> some View {
        if #available(iOS 26, *) {
            if let search {
                self.glassEffect(.regular.interactive(interactive), in: .capsule)
                    .glassEffectID("search", in: search)
            } else {
                self.glassEffect(.regular, in: .capsule)
            }
        } else {
            self.background(.regularMaterial, in: Capsule())
        }
    }
}

private enum ChatModelScope: Hashable {
    case favorites
    case provider(String)
    case all
}

private struct ChatModelBrowser: View {
    let viewModel: OpenClawChatViewModel
    let catalog: ChatModelPickerCatalog
    @Binding var path: [ChatModelPickerRoute]
    @State private var selection: ChatModelScope?
    @State private var searching = false
    @State private var query = ""
    @State private var positions: [ChatModelScope: CGFloat] = [:]
    @State private var position = ScrollPosition(edge: .top)
    @FocusState private var focused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var searchGlass

    private var scope: ChatModelScope {
        self.selection ?? (self.catalog.favorites.isEmpty ? .all : .favorites)
    }

    private var provider: ChatModelProviderSection? {
        guard case let .provider(id) = self.scope else { return nil }
        return self.catalog.providers.first { $0.id == id }
    }

    private var prompt: String {
        switch self.scope {
        case .favorites: String(localized: "Search starred")
        case .all: String(localized: "Search models")
        case let .provider(id): String(format: String(localized: "Search %@"), self.provider?.displayName ?? id)
        }
    }

    var body: some View {
        let term = self.query.trimmingCharacters(in: .whitespacesAndNewlines)
        VStack(spacing: 0) {
            self.header
                .padding(.horizontal, 12)
                .padding(.top, 13)
                .padding(.bottom, 8)
            ZStack {
                self.list(term: "")
                    .scrollPosition(self.$position)
                    .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y + $0.contentInsets.top
                    } action: { _, y in
                        if !self.searching { self.positions[self.scope] = max(0, y) }
                    }
                    .opacity(term.isEmpty ? 1 : 0)
                    .allowsHitTesting(term.isEmpty)
                    .accessibilityHidden(!term.isEmpty)
                if !term.isEmpty {
                    self.list(term: term).id(term)
                }
            }
            if self.viewModel.composerOffersEffortChoices {
                ChatModelPickerEffort(viewModel: self.viewModel)
                    .id(self.viewModel.canonicalModelSelectionID)
            }
        }
        .onAppear { if !self.catalog.providers.isEmpty { self.selection = self.scope } }
        .onChange(of: self.catalog.providers.map(\.id)) { _, ids in
            if case let .provider(id) = self.selection, !ids.contains(id) { self.selection = nil }
            if self.selection == nil, !ids.isEmpty { self.selection = self.scope }
        }
        .onChange(of: self.scope) { _, newScope in
            self.position.scrollTo(y: self.positions[newScope] ?? 0)
        }
    }

    private var header: some View {
        Group {
            if #available(iOS 26, *) {
                GlassEffectContainer(spacing: 6) { self.headerContent }
            } else {
                self.headerContent
            }
        }
        .buttonStyle(.plain)
        .animation(self.reduceMotion ? nil : .snappy(duration: 0.22), value: self.searching)
        .frame(minHeight: 44)
    }

    private var headerContent: some View {
        ZStack(alignment: .trailing) {
            if !self.searching {
                HStack(spacing: 8) {
                    self.filters.pickerGlass()
                    Button {
                        self.searching = true
                    } label: {
                        Image(systemName: "magnifyingglass")
                            .font(OpenClawChatTypography.settingsBody.weight(.medium))
                            .frame(width: 38, height: 38)
                            .pickerGlass(search: self.searchGlass, interactive: true)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel(Text("Search"))
                    .accessibilityIdentifier("chat-model-picker-search")
                }
            } else {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").accessibilityHidden(true)
                    TextField(text: self.$query, prompt: Text(verbatim: self.prompt)) { Text("Search models") }
                        .font(OpenClawChatTypography.body(size: 16, weight: .regular, relativeTo: .callout))
                        .foregroundStyle(.primary)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.search)
                        .focused(self.$focused)
                        .onAppear { self.focused = true }
                        .accessibilityIdentifier("chat-model-picker-query")
                    Button(action: self.closeSearch) {
                        Image(systemName: "xmark.circle.fill")
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel(Text("Close search"))
                    .accessibilityIdentifier("chat-model-picker-close-search")
                }
                .padding(.leading, 13)
                .frame(minHeight: 38)
                .pickerGlass(search: self.searchGlass)
                .accessibilityAction(.escape, self.closeSearch)
            }
        }
    }

    private var filters: some View {
        GeometryReader { proxy in
            let width = max(44, (proxy.size.width - 6) / CGFloat(min(6, self.catalog.providers.count + 2)))
            HStack(spacing: 0) {
                ScrollView(.horizontal) {
                    HStack(spacing: 0) {
                        self.filter(.favorites, title: String(localized: "Favorites"), id: "favorites", width: width) {
                            Image(systemName: "star.fill").font(OpenClawChatTypography.settingsBody)
                        }
                        ForEach(self.catalog.providers) { provider in
                            self.filter(
                                .provider(provider.id),
                                title: self.filterTitle(provider),
                                id: "provider-\(provider.id)",
                                width: width)
                            {
                                ChatProviderMark(providerID: provider.id, size: 18, picker: true)
                            }
                        }
                    }
                }
                .scrollIndicators(.hidden)
                .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
                Menu {
                    Button {
                        self.selection = .all
                    } label: {
                        Label("All models", systemImage: "square.grid.2x2")
                    }
                    .accessibilityIdentifier("chat-model-picker-all")
                    Button {
                        self.path.append(.accounts)
                    } label: {
                        Label("Provider sign in", systemImage: "person.crop.circle")
                    }
                    .accessibilityIdentifier("chat-model-sign-in")
                } label: {
                    Image(systemName: "ellipsis")
                        .font(OpenClawChatTypography.settingsBody.weight(.semibold))
                        .frame(width: width, height: 32)
                        .background(.primary.opacity(self.scope == .all ? 0.09 : 0), in: Capsule())
                        .frame(height: 44)
                        .contentShape(Rectangle())
                }
                .menuOrder(.fixed)
                .accessibilityLabel(Text("More"))
                .accessibilityIdentifier("chat-model-picker-more")
            }
            .padding(.horizontal, 3)
        }
        .frame(height: 44)
        .frame(height: 38)
    }

    private func filterTitle(_ provider: ChatModelProviderSection) -> String {
        guard self.viewModel.modelAvailabilityIsSessionScoped, let need = provider.signInNeed else {
            return provider.displayName
        }
        return [provider.displayName, need.pickerDescription].joined(separator: ", ")
    }

    private func filter(
        _ scope: ChatModelScope,
        title: String,
        id: String,
        width: CGFloat,
        @ViewBuilder icon: () -> some View) -> some View
    {
        Button { self.selection = scope } label: {
            icon()
                .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                .frame(width: width, height: 32)
                .background(Color.primary.opacity(self.scope == scope ? 0.11 : 0), in: Capsule())
                .frame(height: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(Text(verbatim: title))
        .accessibilityAddTraits(self.scope == scope ? .isSelected : [])
        .accessibilityIdentifier("chat-model-picker-\(id)")
    }

    private func closeSearch() {
        self.focused = false
        self.query = ""
        self.searching = false
        self.position.scrollTo(y: self.positions[self.scope] ?? 0)
    }

    private func list(term: String) -> some View {
        let models = self.models(matching: term)
        return ScrollView {
            LazyVStack(spacing: 0) {
                if self.viewModel.modelChoices.isEmpty {
                    self.catalogStatus
                } else {
                    if let provider = self.provider, self.viewModel.modelAvailabilityIsSessionScoped,
                       let need = provider.signInNeed
                    {
                        NavigationLink(value: ChatModelPickerRoute.account(provider.id)) {
                            HStack {
                                Text(need == .authFailed ? ChatModelAccountsCopy.signInAgain : ChatModelAccountsCopy
                                    .signIn)
                                    .font(OpenClawChatTypography.settingsBody)
                                Spacer()
                                Image(systemName: "chevron.right").foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 20)
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .accessibilityIdentifier("chat-model-picker-sign-in-\(provider.id)")
                    }
                    if models.isEmpty {
                        Text(term.isEmpty && self.scope == .favorites ? "No favorites" : "No models found")
                            .font(OpenClawChatTypography.settingsBody)
                            .foregroundStyle(.secondary)
                            .padding(.top, 16)
                            .accessibilityIdentifier("chat-model-picker-no-results")
                        Button("Show all models") {
                            self.closeSearch()
                            self.selection = .all
                        }
                        .font(OpenClawChatTypography.settingsBody)
                        .frame(minHeight: 44)
                    }
                    ForEach(models) { model in
                        ChatModelPickerModelRow(
                            viewModel: self.viewModel,
                            model: model,
                            provider: self.servingProvider(for: model),
                            showsProvider: self.scope == .all,
                            onPick: { if self.searching { self.closeSearch() } })
                    }
                }
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .buttonStyle(.plain)
    }

    private func servingProvider(for model: OpenClawChatModelChoice) -> ChatModelProviderSection? {
        if let provider = self.provider { return provider }
        let id = ChatModelPickerStore.effectiveProvider(model)
        return self.catalog.providers.first { $0.id == id }
    }

    private func models(matching term: String) -> [OpenClawChatModelChoice] {
        if term.isEmpty {
            switch self.scope {
            case .favorites: return self.catalog.favorites
            case .provider: return self.provider?.models ?? []
            case .all: return self.catalog.providers.flatMap(\.models)
            }
        }
        let results = self.catalog.search(term)
        guard self.scope != .all else { return results }
        let ids = Set(results.map(\.selectionID))
        return (self.provider?.models ?? self.catalog.favorites).filter { ids.contains($0.selectionID) }
    }

    @ViewBuilder private var catalogStatus: some View {
        if let message = self.viewModel.modelCatalogMessage {
            Text(message).font(OpenClawChatTypography.settingsBody).foregroundStyle(.secondary)
                .padding().accessibilityIdentifier("chat-model-picker-message")
        }
        if self.viewModel.modelCatalogIssue != nil {
            ChatModelSignInButtonRow(
                title: ChatModelAccountsCopy.tryAgain,
                isBusy: false,
                id: "chat-model-picker-try-again")
            {
                await self.viewModel.retryModelCatalog()
            }
        } else {
            ProgressView().frame(maxWidth: .infinity).padding()
        }
    }
}

private struct ChatModelPickerModelRow: View {
    let viewModel: OpenClawChatViewModel
    let model: OpenClawChatModelChoice
    let provider: ChatModelProviderSection?
    let showsProvider: Bool
    let onPick: () -> Void

    var body: some View {
        let unavailable = self.viewModel.modelUnavailableDescription(self.model)
        let current = self.viewModel.isCurrentPickerModel(self.model)
        let favorite = self.viewModel.modelPickerFavorites.contains(self.model.selectionID)
        let name = OpenClawChatViewModel.shortModelLabel(
            name: self.model.name,
            provider: self.model.provider,
            modelID: self.model.modelID)
        let providerName = self.provider?.displayName ?? self.model.provider
        HStack(spacing: 0) {
            Button {
                if !current { self.viewModel.selectModel(self.model.selectionID) }
                self.onPick()
            } label: {
                HStack(spacing: 9) {
                    ChatProviderMark(providerID: self.provider?.id ?? self.model.provider, size: 16, picker: true)
                        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: name)
                            .font(OpenClawChatTypography.body(
                                size: 16,
                                weight: current ? .semibold : .regular,
                                relativeTo: .callout))
                            .fixedSize(horizontal: false, vertical: true)
                        if self.showsProvider || unavailable != nil {
                            Text(verbatim: [self.showsProvider ? providerName : nil, unavailable].compactMap(\.self)
                                .joined(separator: " · "))
                                .font(OpenClawChatTypography.settingsFootnote).foregroundStyle(.secondary)
                        }
                    }
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if current { ChatSelectionCheck().dynamicTypeSize(...DynamicTypeSize.xxxLarge) }
                }
                .padding(.leading, 19)
                .padding(.vertical, 6)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .disabled(unavailable != nil || self.viewModel.composerModelChoicesLocked)
            .accessibilityLabel(Text(verbatim: [name, providerName, unavailable].compactMap(\.self)
                    .joined(separator: ", ")))
            .accessibilityAddTraits(current ? .isSelected : [])
            .accessibilityIdentifier("chat-model-picker-model-\(self.model.selectionID)")
            Button { self.viewModel.toggleModelPinned(self.model.selectionID) } label: {
                Image(systemName: favorite ? "star.fill" : "star")
                    .font(OpenClawChatTypography.body(size: 15, weight: .regular, relativeTo: .callout))
                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                    .foregroundStyle(favorite ? Color.primary : Color.secondary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(favorite ? "Remove from Favorites" : "Add to Favorites")
            .accessibilityValue(Text(verbatim: name + ", " + providerName))
            .accessibilityIdentifier("chat-model-picker-star-\(self.model.selectionID)")
        }
        .padding(.trailing, 7)
        .background(Color.primary.opacity(current ? 0.045 : 0))
    }
}

/// The mark for the selected row in a selection list. Its weight matches the row's regular body text, as SF
/// Symbols are drawn to, so it reads as a mark rather than a bold glyph; it takes the list's tint.
struct ChatSelectionCheck: View {
    var body: some View {
        Image(systemName: "checkmark")
            .font(.body.weight(.regular))
            .foregroundStyle(.tint)
            .accessibilityHidden(true)
    }
}
#endif
