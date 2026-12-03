import AppKit
import Foundation

@MainActor
final class ClipboardViewModel: ObservableObject {
    private(set) var query = ""
    @Published var selectedID: UUID?
    @Published private var loadedItemCount = pageSize
    @Published private(set) var scrollToTopRequest = 0
    @Published private(set) var keyboardSelectionRequest = 0
    @Published private(set) var filteredItems: [ClipboardRecord]
    @Published private(set) var showsStarredOnly = false
    @Published private(set) var showsTaggedOnly = false
    @Published private(set) var usesRegex = false
    @Published private(set) var hasInvalidRegex = false

    let store: ClipboardHistoryStore
    var onChoose: (() -> Void)?
    private static let pageSize = 50
    private let searchDebounceNanoseconds: UInt64 = 35_000_000
    private var itemLimit: Int?
    private var pointerSelectionEnabled = false
    private var searchTask: Task<Void, Never>?
    private var searchGeneration = 0
    private var completedSearchNeedle: String?
    // True from a history change until the repeated search replaces the old results.
    private var searchNeedsRefresh = false

    init(store: ClipboardHistoryStore, itemLimit: Int? = nil) {
        self.store = store
        self.itemLimit = itemLimit
        let initialItems = ClipboardHistoryScope(limit: itemLimit).items(in: store.items)
        filteredItems = initialItems
        selectedID = initialItems.first?.id
    }

    var selectedItem: ClipboardRecord? {
        guard let selectedID, filteredItems.contains(where: { $0.id == selectedID }) else { return nil }
        // Recapture preserves identity but can replace a payload before results refresh.
        return store.items.first { $0.id == selectedID }
    }

    /// Resolve the displayed selection against the current allowance before acting on it.
    private var actionableSelection: ClipboardRecord? {
        guard let selectedID, let displayed = filteredItems.first(where: { $0.id == selectedID }),
              let current = accessibleItems.first(where: { $0.id == selectedID }) else { return nil }
        let needle = normalizedQuery
        if !needle.isEmpty {
            // A recapture can change a matching source before the view observes it.
            guard !searchNeedsRefresh, completedSearchNeedle?.utf8.elementsEqual(needle.utf8) == true,
                  displayed == current else { return nil }
        }
        return current
    }

    var displayedItems: ArraySlice<ClipboardRecord> {
        filteredItems.prefix(loadedItemCount)
    }

    func prepareForPresentation() {
        pointerSelectionEnabled = false
        reconcileSelection()
        // Default every opening to one newest-first batch and a deterministic top anchor.
        resetPagination()
        selectedID = filteredItems.first?.id
        scrollToTopRequest &+= 1
    }

    /// updateQuery(_:) stores the required text and schedules its search.
    func updateQuery(_ newValue: String) {
        // Regex distinguishes composed accents from their combining sequences.
        guard !query.utf8.elementsEqual(newValue.utf8) else { return }
        query = newValue
        queryDidChange()
    }

    /// Keep current results visible during a search and retain the browsing position on refresh.
    private func queryDidChange(preservingPosition: Bool = false) {
        searchTask?.cancel()
        searchGeneration &+= 1
        let requestedSearchGeneration = searchGeneration
        let needle = normalizedQuery
        guard !needle.isEmpty else {
            clearCompletedSearch()
            filteredItems = accessibleItems
            resetPagination()
            reconcileSelection()
            scrollToTopRequest &+= 1
            return
        }

        let debounceNanoseconds = searchDebounceNanoseconds
        searchTask = Task { [weak self] in
            // Coalesce rapid keystrokes while keeping the current list stable.
            try? await Task.sleep(nanoseconds: debounceNanoseconds)
            guard let self,
                  !Task.isCancelled,
                  self.searchGeneration == requestedSearchGeneration,
                  self.normalizedQuery == needle else { return }
            // Localized matching can gain results as characters are added (e.g. ss matches ß).
            let storeGeneration = self.store.itemsGeneration
            let result = try? await self.store.search(matching: needle, useRegex: self.usesRegex, scope: self.scope)
            guard !Task.isCancelled,
                  self.searchGeneration == requestedSearchGeneration,
                  self.normalizedQuery == needle else { return }
            // Restart if history changed while the actor searched its snapshot.
            guard self.store.itemsGeneration == storeGeneration else {
                self.queryDidChange(preservingPosition: preservingPosition)
                return
            }
            let matches = result ?? []
            self.hasInvalidRegex = result == nil
            self.completedSearchNeedle = needle
            self.searchNeedsRefresh = false
            self.filteredItems = matches
            if preservingPosition {
                self.reconcileSelection(keepingRowLoaded: true)
            } else {
                self.resetPagination()
                self.selectedID = matches.first?.id
                self.scrollToTopRequest &+= 1
            }
        }
    }

    /// resetSearch() cancels searching and restores the accessible history.
    func resetSearch() {
        searchTask?.cancel()
        searchGeneration &+= 1
        clearCompletedSearch()
        guard !query.isEmpty else { return }
        query = ""
        filteredItems = accessibleItems
        resetPagination()
        selectedID = filteredItems.first?.id
        scrollToTopRequest &+= 1
    }

    /// storeDidChange() refreshes results after the history changes.
    func storeDidChange() {
        // Repeat an active search against the new history snapshot.
        if !normalizedQuery.isEmpty {
            // Remove inaccessible results immediately, before the new search completes.
            let current = Dictionary(uniqueKeysWithValues: accessibleItems.map { ($0.id, $0) })
            filteredItems = filteredItems.compactMap { current[$0.id] }
            reconcileSelection()
            // Block actions on the old results. The store's generation cannot do this:
            // it also advances when a change leaves the items equal, and no refresh follows.
            searchNeedsRefresh = true
            // Only a completed search for this query has a position worth keeping.
            queryDidChange(preservingPosition: completedSearchNeedle?.utf8.elementsEqual(normalizedQuery.utf8) == true)
            return
        }
        // Without a query, refresh browsing within the current filters.
        filteredItems = accessibleItems
        reconcileSelection(keepingRowLoaded: true)
    }

    /// updateItemLimit(_:) applies the required value; nil restores all items.
    func updateItemLimit(_ newValue: Int?) {
        itemLimit = newValue.map { max($0, 1) }
        searchTask?.cancel()
        searchGeneration &+= 1
        clearCompletedSearch()
        query = ""
        filteredItems = accessibleItems
        resetPagination()
        selectedID = filteredItems.first?.id
        scrollToTopRequest &+= 1
    }

    // toggleStarredFilter(): Toggle saved-only results, keeping the tag filter
    // and query in effect.
    func toggleStarredFilter() {
        showsStarredOnly.toggle()
        filtersDidChange()
    }

    // toggleTaggedFilter(): Toggle tagged-only results, keeping the star filter
    // and query in effect.
    func toggleTaggedFilter() {
        showsTaggedOnly.toggle()
        filtersDidChange()
    }

    /// Reinterpret the existing text without replacing it or moving the caret.
    func toggleRegexSearch() {
        usesRegex.toggle()
        clearCompletedSearch()
        queryDidChange()
    }

    // filtersDidChange(): Reset results to allowed items under both filters,
    // then cancel stale searches and reapply the current query.
    private func filtersDidChange() {
        clearCompletedSearch()
        filteredItems = accessibleItems
        resetPagination()
        selectedID = filteredItems.first?.id
        queryDidChange()
        scrollToTopRequest &+= 1
    }

    // Free access reserves at most three of its five slots for saved items.
    private var starLimit: Int? { itemLimit.map { min(3, $0) } }

    // Whether the current selection can change its saved state.
    var canStarSelectedItem: Bool {
        guard let selectedItem else { return false }
        // The cap restricts additions, not removal of existing stars.
        if selectedItem.isStarred { return true }
        return starLimit.map { store.items.filter(\.isStarred).count < $0 } ?? true
    }

    // toggleSelectedStar(): Persist a valid selection's star and refresh
    // results.
    func toggleSelectedStar() {
        // Ignore stale search results and items outside the current allowance.
        guard let selectedItem = actionableSelection else { return }
        store.setStarred(selectedItem, starred: !selectedItem.isStarred, limit: starLimit)
        storeDidChange()
    }

    // updateTags(id, input): Save comma-separated input for the required item
    // ID only while that item remains accessible.
    func updateTags(for id: UUID, input: String) {
        guard let record = accessibleItems.first(where: { $0.id == id }) else { return }
        store.updateTags(record, input: input)
        storeDidChange()
    }

    /// loadMoreIfNeeded(afterDisplaying:) appends a page once one of the last five rows appears.
    func loadMoreIfNeeded(afterDisplaying id: UUID) {
        guard loadedItemCount < filteredItems.count,
              displayedItems.suffix(5).contains(where: { $0.id == id }) else { return }
        // Keep earlier rows in place when extending the lazy stack.
        loadedItemCount += Self.pageSize
    }

    /// reconcileSelection([keepingRowLoaded = false]) keeps a selection that still exists, or
    /// selects the first row. It can also load the pages up to the selected row.
    func reconcileSelection(keepingRowLoaded: Bool = false) {
        guard let selectedID, let index = filteredItems.firstIndex(where: { $0.id == selectedID }) else {
            selectedID = filteredItems.first?.id
            return
        }
        // New copies can push the selected row past the last loaded page.
        if keepingRowLoaded { loadPage(containing: index) }
    }

    func select(_ id: UUID) {
        guard selectedID != id,
              filteredItems.contains(where: { $0.id == id }) else { return }
        selectedID = id
    }

    /// Enables hover selection after the pointer moves.
    func enablePointerSelection() {
        pointerSelectionEnabled = true
    }

    /// Selects the hovered item when pointer selection is enabled.
    func selectFromPointer(_ id: UUID) {
        guard pointerSelectionEnabled else { return }
        select(id)
    }

    func moveSelection(by offset: Int) {
        let records = filteredItems
        guard !records.isEmpty else { selectedID = nil; return }
        let current = selectedID.flatMap { id in records.firstIndex { $0.id == id } } ?? 0
        let target = min(max(current + offset, 0), records.count - 1)
        // Include the destination before the view scrolls to it.
        loadPage(containing: target)
        selectedID = records[target].id
        keyboardSelectionRequest &+= 1
    }

    /// chooseSelected([to:]) restores the selection to the given pasteboard or the system clipboard.
    func chooseSelected(to pasteboard: NSPasteboard = .general) {
        // Never paste a selection from an old query or history snapshot.
        guard let selectedItem = actionableSelection,
              store.restore(selectedItem, to: pasteboard) else { return }
        onChoose?()
    }

    /// deleteSelected() removes the current valid selection from history.
    func deleteSelected() {
        // Never delete a selection from an old query or history snapshot.
        guard let selectedItem = actionableSelection else { return }
        // Metadata can change without changing identity; locate by ID.
        let records = filteredItems
        let index = records.firstIndex(where: { $0.id == selectedItem.id }) ?? 0
        store.delete(selectedItem)
        filteredItems.removeAll { $0.id == selectedItem.id }
        // Select the next row, or the previous one when deleting the last row.
        let remaining = filteredItems
        selectedID = remaining.isEmpty ? nil : remaining[min(index, remaining.count - 1)].id
    }

    /// waitForSearchCompletion() awaits the latest search and any restart.
    func waitForSearchCompletion() async {
        while true {
            let awaitedGeneration = searchGeneration
            await searchTask?.value
            // Follow a search restarted after its source history changed.
            if awaitedGeneration == searchGeneration { return }
        }
    }

    // The allowance and filters shared by browsing and searching.
    private var scope: ClipboardHistoryScope {
        ClipboardHistoryScope(limit: itemLimit, starredOnly: showsStarredOnly, taggedOnly: showsTaggedOnly)
    }

    private var accessibleItems: [ClipboardRecord] {
        scope.items(in: store.items)
    }

    private var normalizedQuery: String {
        usesRegex ? query : query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// clearCompletedSearch() invalidates the completed query and its results.
    private func clearCompletedSearch() {
        hasInvalidRegex = false
        completedSearchNeedle = nil
        searchNeedsRefresh = false
    }

    /// resetPagination() returns to the first page of rows.
    private func resetPagination() {
        loadedItemCount = Self.pageSize
    }

    /// loadPage(containing:) loads whole pages up to the required row. It never unloads rows.
    private func loadPage(containing index: Int) {
        guard index >= loadedItemCount else { return }
        loadedItemCount = (index / Self.pageSize + 1) * Self.pageSize
    }
}
