// FineTune/Views/Components/AutoEQSearchPanel.swift
import SwiftUI

/// Search panel for selecting AutoEQ headphone correction profiles.
/// Two-zone layout: Status Zone (profile card or empty state)
/// above Browse Zone (search + favorites/results + import).
struct AutoEQSearchPanel: View {
    let profileManager: AutoEQProfileManager
    let favoriteIDs: Set<String>
    let selectedProfileID: String?
    let onSelect: (AutoEQProfile?) -> Void
    let onDismiss: () -> Void
    let onImport: () -> Void
    let onToggleFavorite: (String) -> Void
    let importErrorMessage: String?
    var isCorrectionEnabled: Bool = false
    var onCorrectionToggle: ((Bool) -> Void)?
    var preampEnabled: Bool = true
    var onPreampToggle: (() -> Void)?

    @State private var searchText = ""
    @State private var debouncedQuery = ""
    @State private var hoveredID: String?
    @State private var starHoveredID: String?
    @State private var debounceTask: Task<Void, Never>?
    @State private var highlightedIndex: Int?
    @State private var cachedSearchResult = AutoEQSearchResult(entries: [], totalCount: 0)
    @State private var loadingProfileID: String?
    @State private var fetchError: String?
    @FocusState private var isSearchFocused: Bool

    private let maxVisibleItems = 6
    private let itemHeight: CGFloat = 28
    private var listHeight: CGFloat { CGFloat(maxVisibleItems) * itemHeight }

    // MARK: - Navigable Items

    /// Selectable rows for keyboard navigation (browse zone only).
    private enum NavigableItem: Equatable {
        case searchResult(String)
        case favorite(String)

        var profileID: String {
            switch self {
            case .searchResult(let id), .favorite(let id): return id
            }
        }

        var itemID: String {
            switch self {
            case .searchResult(let id): return "result_\(id)"
            case .favorite(let id): return "fav_\(id)"
            }
        }
    }

    private var navigableItems: [NavigableItem] {
        if !debouncedQuery.isEmpty {
            return results
                .filter { $0.id != selectedProfileID }
                .map { .searchResult($0.id) }
        } else {
            return resolvedFavorites.map { .favorite($0.id) }
        }
    }

    // MARK: - Computed Results

    private var results: [AutoEQCatalogEntry] {
        let all = cachedSearchResult.entries
        let (favs, rest) = all.reduce(into: ([AutoEQCatalogEntry](), [AutoEQCatalogEntry]())) { acc, e in
            if favoriteIDs.contains(e.id) { acc.0.append(e) } else { acc.1.append(e) }
        }
        return favs + rest
    }

    /// Resolved favorite entries for empty-search display.
    private var resolvedFavorites: [AutoEQCatalogEntry] {
        let catalog = profileManager.catalogEntries
        return favoriteIDs
            .compactMap { id in catalog.first(where: { $0.id == id }) }
            .filter { $0.id != selectedProfileID }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private var favoritePrefixCount: Int {
        var count = 0
        for entry in results {
            if favoriteIDs.contains(entry.id) { count += 1 } else { break }
        }
        return count
    }

    /// Resolved display info for the status card.
    private var cardProfileInfo: (name: String, source: String?)? {
        guard let selectedID = selectedProfileID else { return nil }
        if let profile = profileManager.profile(for: selectedID) {
            let source = profile.source == .imported ? "Imported" : profile.measuredBy
            return (profile.name, source)
        } else if let entry = profileManager.catalogEntry(for: selectedID) {
            return (entry.name, entry.measuredBy)
        }
        return nil
    }

    // MARK: - Body

    var body: some View {
        VStack(spacing: 0) {
            statusZone

            Divider()
                .padding(.horizontal, DesignTokens.Spacing.xs)

            searchField

            Divider()
                .padding(.horizontal, DesignTokens.Spacing.xs)

            browseZone

            catalogError

            Divider()
                .padding(.horizontal, DesignTokens.Spacing.xs)

            importButton

            errorMessages
        }
        .animation(.easeInOut(duration: 0.2), value: fetchError)
        .animation(.easeInOut(duration: 0.2), value: importErrorMessage)
        .onKeyPress(.downArrow) {
            moveHighlight(direction: 1)
            return .handled
        }
        .onKeyPress(.upArrow) {
            moveHighlight(direction: -1)
            return .handled
        }
        .onKeyPress(.return) {
            activateHighlighted()
            return .handled
        }
        .onKeyPress(.escape) {
            onDismiss()
            return .handled
        }
        .onChange(of: searchText) { _, newValue in
            debounceTask?.cancel()
            debounceTask = Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(150))
                guard !Task.isCancelled else { return }
                debouncedQuery = newValue
            }
        }
        .onChange(of: debouncedQuery) { _, newQuery in
            highlightedIndex = nil
            cachedSearchResult = profileManager.search(query: newQuery)
        }
        .onChange(of: profileManager.searchRevision) { _, _ in
            cachedSearchResult = profileManager.search(query: debouncedQuery)
        }
        .onAppear {
            isSearchFocused = true
            profileManager.openCatalog()
        }
        .onDisappear { profileManager.closeCatalog() }
    }

    // MARK: - Status Zone

    @ViewBuilder
    private var statusZone: some View {
        if let selectedID = selectedProfileID, let info = cardProfileInfo {
            statusCard(id: selectedID, name: info.name, source: info.source)
                .transition(.opacity)
        } else if selectedProfileID != nil {
            statusCardLoading
                .transition(.opacity)
        } else {
            emptyStateView
                .transition(.opacity)
        }
    }

    // MARK: - Empty State

    private var emptyStateView: some View {
        VStack(spacing: DesignTokens.Spacing.xs) {
            Image(systemName: "wand.and.sparkles")
                .font(.title2)
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(.secondary)

            Text("No correction active")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)

            Text("Search or pick a favorite below")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 14)
        .padding(.horizontal, DesignTokens.Spacing.md)
        .overlay(
            RoundedRectangle(cornerRadius: DesignTokens.Radius.control, style: .continuous)
                .strokeBorder(
                    DesignTokens.Colors.autoEQEmptyBorder,
                    style: StrokeStyle(lineWidth: 1, dash: [5, 3])
                )
        )
        .padding(DesignTokens.Spacing.sm)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("No correction active. Search or pick a favorite below.")
    }

    // MARK: - Loading Placeholder

    private var statusCardLoading: some View {
        HStack(spacing: DesignTokens.Spacing.sm) {
            ProgressView()
                .controlSize(.small)
            Text("Loading profile...")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 14)
        .padding(.horizontal, DesignTokens.Spacing.md)
        .overlay(
            RoundedRectangle(cornerRadius: DesignTokens.Radius.control, style: .continuous)
                .strokeBorder(DesignTokens.Colors.autoEQEmptyBorder, lineWidth: 1)
        )
        .padding(DesignTokens.Spacing.sm)
    }

    // MARK: - Status Section (flat, no card container)

    @ViewBuilder
    private func statusCard(id: String, name: String, source: String?) -> some View {
        let isFavorited = favoriteIDs.contains(id)
        let isStarHovered = starHoveredID == id

        VStack(spacing: DesignTokens.Spacing.sm) {
            // Profile info + action buttons
            HStack(alignment: .top, spacing: DesignTokens.Spacing.xs) {
                VStack(alignment: .leading, spacing: DesignTokens.Spacing.xxs) {
                    Text(name)
                        .font(DesignTokens.Typography.cardProfileName)
                        .foregroundStyle(
                            isCorrectionEnabled
                                ? DesignTokens.Colors.textPrimary
                                : DesignTokens.Colors.textSecondary
                        )
                        .lineLimit(1)

                    if let source {
                        Text(source)
                            .font(DesignTokens.Typography.cardSource)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 0)

                HStack(spacing: DesignTokens.Spacing.xs) {
                    // Star button (always visible)
                    Button {
                        onToggleFavorite(id)
                    } label: {
                        Image(systemName: isFavorited ? "star.fill" : "star")
                            .font(.subheadline)
                            .symbolRenderingMode(.hierarchical)
                            .foregroundStyle(
                                starColor(isFavorited: isFavorited, isStarHovered: isStarHovered)
                            )
                            .frame(width: 20, height: 20)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .onHover { starHoveredID = $0 ? id : nil }
                    .animation(DesignTokens.Animation.hover, value: isStarHovered)
                    .accessibilityLabel(isFavorited ? "Remove from favorites" : "Add to favorites")

                    // Remove button
                    Button {
                        onSelect(nil)
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(
                                hoveredID == "_remove"
                                    ? Color.primary
                                    : Color.secondary
                            )
                            .frame(width: 20, height: 20)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .whenHovered { hoveredID = $0 ? "_remove" : nil }
                    .accessibilityLabel("Remove correction profile")
                    .accessibilityHint("Returns to no correction state")
                }
            }

            // Mini toggle switches
            HStack(spacing: 10) {
                miniToggle(
                    label: "Correction",
                    isOn: isCorrectionEnabled
                ) { onCorrectionToggle?(!isCorrectionEnabled) }

                miniToggle(
                    label: "Preamp",
                    isOn: preampEnabled
                ) { onPreampToggle?() }

                Spacer()
            }
        }
        .padding(.horizontal, DesignTokens.Spacing.sm)
        .padding(.vertical, DesignTokens.Spacing.sm)
        .animation(.easeInOut(duration: 0.15), value: isCorrectionEnabled)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(name) correction profile")
    }

    // MARK: - Mini Toggle

    private func miniToggle(
        label: String,
        isOn: Bool,
        action: @escaping () -> Void
    ) -> some View {
        HStack(spacing: DesignTokens.Spacing.xs) {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)

            Toggle(
                label,
                isOn: Binding(get: { isOn }, set: { _ in action() })
            )
            .toggleStyle(.switch)
            .controlSize(.mini)
            .scaleEffect(0.65)
            .labelsHidden()
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(label)
        .accessibilityValue(isOn ? "On" : "Off")
    }

    // MARK: - Search Field

    private var searchField: some View {
        HStack(spacing: DesignTokens.Spacing.sm) {
            Image(systemName: "magnifyingglass")
                .font(.callout)
                .foregroundStyle(.secondary)

            TextField("Search headphones...", text: $searchText)
                .textFieldStyle(.plain)
                .font(.callout)
                .foregroundStyle(DesignTokens.Colors.textPrimary)
                .focused($isSearchFocused)
                .accessibilityLabel("Search headphones")

            if !searchText.isEmpty {
                Button("Clear search", systemImage: "xmark.circle.fill") {
                    searchText = ""
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.plain)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, DesignTokens.Spacing.sm)
        .padding(.vertical, DesignTokens.Spacing.sm)
    }

    // MARK: - Browse Zone

    @ViewBuilder
    private var browseZone: some View {
        if profileManager.catalogState == .loading && profileManager.catalogEntries.isEmpty {
            HStack(spacing: DesignTokens.Spacing.sm) {
                ProgressView()
                    .controlSize(.small)
                Text("Loading headphone catalog...")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, minHeight: listHeight)
        } else if debouncedQuery.isEmpty {
            let favorites = resolvedFavorites
            if favorites.isEmpty {
                Text("Type to search headphones")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: listHeight)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            Text("Favorites")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, DesignTokens.Spacing.sm)
                                .padding(.top, DesignTokens.Spacing.xs)

                            ForEach(favorites) { entry in
                                catalogEntryRow(entry, itemIDPrefix: "fav_")
                                    .id(entry.id)
                            }
                        }
                        .padding(.horizontal, DesignTokens.Spacing.xs)
                        .padding(.vertical, DesignTokens.Spacing.xs)
                    }
                    .frame(height: listHeight)
                    .onChange(of: highlightedIndex) { _, _ in
                        scrollToHighlighted(proxy: proxy)
                    }
                }
            }
        } else if results.isEmpty {
            Text("No profiles found")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: listHeight)
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 2) {
                        let favCount = favoritePrefixCount
                        ForEach(Array(results.enumerated()), id: \.element.id) { index, entry in
                            if index == favCount && favCount > 0 {
                                Divider()
                                    .padding(.horizontal, DesignTokens.Spacing.sm)
                                    .padding(.vertical, 2)
                            }
                            catalogEntryRow(entry, itemIDPrefix: "result_")
                                .id(entry.id)
                        }
                    }
                    .padding(.horizontal, DesignTokens.Spacing.xs)
                    .padding(.vertical, DesignTokens.Spacing.xs)
                }
                .frame(height: listHeight)
                .onChange(of: highlightedIndex) { _, _ in
                    scrollToHighlighted(proxy: proxy)
                }
            }

            resultCountLabel
        }
    }

    // MARK: - Catalog Error

    @ViewBuilder
    private var catalogError: some View {
        if case .error(let message) = profileManager.catalogState,
           profileManager.catalogEntries.isEmpty {
            HStack(spacing: DesignTokens.Spacing.xs) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.caption)
                Text(message)
                    .font(.caption)
            }
            .foregroundStyle(.red.opacity(0.9))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, DesignTokens.Spacing.sm)
            .padding(.bottom, DesignTokens.Spacing.xs)
        }
    }

    // MARK: - Import Button

    private var importButton: some View {
        Button {
            onImport()
        } label: {
            HStack {
                Image(systemName: "square.and.arrow.down")
                    .font(.caption)
                Text("Import ParametricEQ.txt...")
                    .font(.subheadline)
            }
            .foregroundStyle(DesignTokens.Colors.textSecondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, DesignTokens.Spacing.sm)
            .frame(height: itemHeight)
            .background(
                RoundedRectangle(cornerRadius: DesignTokens.Radius.menuItem, style: .continuous)
                    .fill(hoveredID == "_import" ? DesignTokens.Colors.rowHover : Color.clear)
            )
        }
        .buttonStyle(.plain)
        .whenHovered { hoveredID = $0 ? "_import" : nil }
        .accessibilityLabel("Import custom profile")
        .accessibilityHint("Opens file picker for ParametricEQ.txt files")
        .padding(.horizontal, DesignTokens.Spacing.xs)
        .padding(.bottom, DesignTokens.Spacing.xs)
    }

    // MARK: - Error Messages

    @ViewBuilder
    private var errorMessages: some View {
        if let errorMessage = fetchError ?? importErrorMessage {
            Text(errorMessage)
                .font(.caption)
                .foregroundStyle(.red.opacity(0.9))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, DesignTokens.Spacing.sm)
                .padding(.bottom, DesignTokens.Spacing.xs)
                .transition(.opacity)
        }
    }

    // MARK: - Result Count

    @ViewBuilder
    private var resultCountLabel: some View {
        let total = cachedSearchResult.totalCount
        let shown = cachedSearchResult.entries.count
        if total > shown {
            Text("Showing \(shown) of \(total) results")
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.vertical, DesignTokens.Spacing.xxs)
        } else if total > 0 {
            Text("\(total) results")
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.vertical, DesignTokens.Spacing.xxs)
        }
    }

    // MARK: - Catalog Entry Row

    @ViewBuilder
    private func catalogEntryRow(_ entry: AutoEQCatalogEntry, itemIDPrefix: String) -> some View {
        let isSelected = entry.id == selectedProfileID
        let isFavorited = favoriteIDs.contains(entry.id)
        let itemID = "\(itemIDPrefix)\(entry.id)"
        let isRowHovered = hoveredID == entry.id
        let isStarHovered = starHoveredID == entry.id
        let isRowHighlighted = isHighlighted(itemID)
        let isLoading = loadingProfileID == entry.id

        HStack {
            VStack(alignment: .leading, spacing: 1) {
                Text(entry.name)
                    .font(.subheadline.weight(isSelected ? .semibold : .regular))
                    .foregroundStyle(DesignTokens.Colors.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Text(entry.measuredBy)
                    .font(DesignTokens.Typography.cardSource)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer()

            if isLoading {
                ProgressView()
                    .controlSize(.mini)
            } else {
                starButton(
                    id: entry.id,
                    isFavorited: isFavorited,
                    isVisible: isRowHovered || isRowHighlighted,
                    isStarHovered: isStarHovered
                )

                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(Color.accentColor)
                }
            }
        }
        .padding(.horizontal, DesignTokens.Spacing.sm)
        .frame(height: itemHeight)
        .background(
            RoundedRectangle(cornerRadius: DesignTokens.Radius.menuItem, style: .continuous)
                .fill(rowHighlight(for: itemID, isHovered: isRowHovered))
        )
        .contentShape(Rectangle())
        .onTapGesture {
            selectCatalogEntry(entry)
        }
        .accessibilityAddTraits(.isButton)
        .whenHovered { isHovered in
            hoveredID = isHovered ? entry.id : nil
            if isHovered { highlightedIndex = nil }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(entry.name)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityHint("Apply this correction profile")
    }

    // MARK: - Star Button (browse zone rows)

    @ViewBuilder
    private func starButton(
        id: String,
        isFavorited: Bool,
        isVisible: Bool,
        isStarHovered: Bool
    ) -> some View {
        if isFavorited || isVisible {
            Button {
                onToggleFavorite(id)
            } label: {
                Image(systemName: isFavorited ? "star.fill" : "star")
                    .font(.caption)
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(
                        starColor(isFavorited: isFavorited, isStarHovered: isStarHovered)
                    )
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { starHoveredID = $0 ? id : nil }
            .animation(DesignTokens.Animation.hover, value: isStarHovered)
            .accessibilityLabel(isFavorited ? "Remove from favorites" : "Add to favorites")
        }
    }

    // MARK: - Async Selection

    private func selectCatalogEntry(_ entry: AutoEQCatalogEntry) {
        guard loadingProfileID == nil else { return }
        loadingProfileID = entry.id
        fetchError = nil

        Task { @MainActor in
            if let profile = await profileManager.resolveProfile(for: entry) {
                onSelect(profile)
                onDismiss()
            } else {
                fetchError = "Failed to load \(entry.name)"
                Task {
                    try? await Task.sleep(for: .seconds(3))
                    if fetchError != nil { fetchError = nil }
                }
            }
            loadingProfileID = nil
        }
    }

    // MARK: - Keyboard Navigation

    private func moveHighlight(direction: Int) {
        let items = navigableItems
        guard !items.isEmpty else { return }

        if let current = highlightedIndex {
            let newIndex = current + direction
            if newIndex >= 0 && newIndex < items.count {
                highlightedIndex = newIndex
            }
        } else {
            highlightedIndex = direction > 0 ? 0 : items.count - 1
        }
        hoveredID = nil
    }

    private func activateHighlighted() {
        let items = navigableItems
        guard let index = highlightedIndex, index < items.count else { return }

        let profileID = items[index].profileID
        if let profile = profileManager.profile(for: profileID) {
            onSelect(profile)
            onDismiss()
        } else if let entry = profileManager.catalogEntries.first(where: { $0.id == profileID }) {
            selectCatalogEntry(entry)
        }
    }

    private func scrollToHighlighted(proxy: ScrollViewProxy) {
        let items = navigableItems
        guard let index = highlightedIndex, index < items.count else { return }
        let profileID = items[index].profileID
        withAnimation(.easeOut(duration: 0.1)) {
            proxy.scrollTo(profileID, anchor: .center)
        }
    }

    // MARK: - Helpers

    private func isHighlighted(_ itemID: String) -> Bool {
        guard let index = highlightedIndex else { return false }
        let items = navigableItems
        guard index < items.count else { return false }
        return items[index].itemID == itemID
    }

    private func rowHighlight(for itemID: String, isHovered: Bool) -> Color {
        (isHovered || isHighlighted(itemID)) ? DesignTokens.Colors.rowHover : Color.clear
    }

    private func starColor(isFavorited: Bool, isStarHovered: Bool) -> Color {
        if isFavorited {
            return DesignTokens.Colors.interactiveActive
        } else if isStarHovered {
            return DesignTokens.Colors.interactiveHover
        } else {
            return DesignTokens.Colors.interactiveDefault
        }
    }
}
