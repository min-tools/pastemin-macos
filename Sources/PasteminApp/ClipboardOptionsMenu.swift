import AppKit
import SwiftUI

extension Notification.Name {
    static let activateClipboardShortcutRecorder = Notification.Name(
        "tools.min.pastemin.activateShortcutRecorder"
    )
    static let activateClipboardRetentionPicker = Notification.Name(
        "tools.min.pastemin.activateRetentionPicker"
    )
}

/// One metric system for every row so titles, dividers and controls share the same edges.
private enum OptionsMetrics {
    /// Distance from the highlight edge to titles, dividers and the trailing control edge.
    static let inset: CGFloat = 10
    /// Even gap between the dropdown's edge and the row highlights on every side.
    static let edgePadding: CGFloat = 6
    static let width: CGFloat = 360
    static let actionRowHeight: CGFloat = 28
    static let controlRowHeight: CGFloat = 38
    static let detailRowHeight: CGFloat = 48
    static let controlWidth: CGFloat = 118
    static let controlHeight: CGFloat = 28
    static let highlightRadius: CGFloat = 6
}

struct ClipboardOptionsMenuView: View {
    @ObservedObject var model: ClipboardViewModel
    @ObservedObject var preferences: ClipboardPreferences
    @ObservedObject var store: ClipboardHistoryStore
    @ObservedObject var selection: OptionsSelectionModel
    let recordingChanged: (Bool) -> Void
    let showPurchases: () -> Void
    let showPrivacyPolicy: () -> Void
    let showAbout: () -> Void
    let revealStorage: () -> Void
    let clearCurrentClipboard: () -> Void
    let clearHistory: () -> Void
    let dismiss: () -> Void

    var body: some View {
        // Count stored items, not distinct tags, including history outside
        // the current search, filters and Free allowance.
        let starredCount = store.items.reduce(0) { $0 + ($1.isStarred ? 1 : 0) }
        let taggedCount = store.items.reduce(0) { $0 + ($1.tagNames.isEmpty ? 0 : 1) }
        return VStack(spacing: 0) {
            // Both filters narrow the list behind the dropdown and stay until turned off.
            OptionsActionRow(
                row: .starred,
                title: localized("starred_items", "Starred Items"),
                count: starredCount,
                isOn: model.showsStarredOnly,
                selection: selection,
                action: dismissThen(model.toggleStarredFilter)
            )
            OptionsActionRow(
                row: .tagged,
                title: localized("tagged_items", "Tagged Items"),
                count: taggedCount,
                isOn: model.showsTaggedOnly,
                selection: selection,
                action: dismissThen(model.toggleTaggedFilter)
            )
            OptionsActionRow(
                row: .regex,
                title: localized("regex_search", "Regex Search"),
                shortcut: "⌘R",
                isOn: model.usesRegex,
                selection: selection,
                action: dismissThen(model.toggleRegexSearch)
            )

            OptionsDivider()

            OptionsActionRow(
                row: .clearCurrent,
                title: localized("clear_current_clipboard", "Clear Current Clipboard"),
                selection: selection,
                action: dismissThen(clearCurrentClipboard)
            )
            OptionsActionRow(
                row: .clearHistory,
                title: localized("clear_history_ellipsis", "Clear History…"),
                selection: selection,
                action: dismissThen(clearHistory)
            )

            OptionsDivider()

            OptionsControlRow(
                row: .retention,
                title: localized("keep_copied_items", "Keep Copied Items"),
                selection: selection
            ) {
                SettingsPopUpPicker(
                    selection: $preferences.retention,
                    options: RetentionPeriod.allCases,
                    title: { $0.title },
                    accessibilityLabel: localized("keep_copied_items", "Keep Copied Items"),
                    activationNotification: .activateClipboardRetentionPicker
                )
                .frame(width: OptionsMetrics.controlWidth, height: OptionsMetrics.controlHeight)
            }

            OptionsControlRow(
                row: .menuBar,
                title: localized("show_in_menu_bar", "Show in Menu Bar"),
                selection: selection
            ) {
                Toggle("", isOn: $preferences.showInMenuBar)
                    .labelsHidden()
                    .toggleStyle(.switch)
            }

            #if !PASTEMIN_APP_STORE
            // Automatic paste is available only in the local edition.
            OptionsControlRow(
                row: .automaticPaste,
                title: localized("paste_automatically", "Paste Automatically"),
                detail: automaticPasteDetail,
                selection: selection
            ) {
                Toggle("", isOn: automaticPasteBinding)
                    .labelsHidden()
                    .toggleStyle(.switch)
            }
            #endif

            OptionsDivider()

            OptionsControlRow(
                row: .shortcut,
                title: localized("show_pastemin", "Show Pastemin"),
                selection: selection
            ) {
                ShortcutRecorder(
                    shortcut: $preferences.shortcut,
                    recordingChanged: recordingChanged
                )
                .frame(width: OptionsMetrics.controlWidth, height: OptionsMetrics.controlHeight)
            }

            // Surface registration failures without hiding the shortcut
            // control.
            if let error = preferences.hotKeyError {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, OptionsMetrics.inset)
                    .padding(.bottom, 8)
            }

            OptionsControlRow(
                row: .storage,
                title: localized("local_storage", "Local Storage"),
                detail: localStorageDetail,
                selection: selection
            ) {
                Button(localized("show_in_finder", "Show in Finder"), action: dismissThen(revealStorage))
            }

            OptionsActionRow(
                row: .purchases,
                title: "Pastemin Pro…",
                selection: selection,
                action: dismissThen(showPurchases)
            )

            OptionsDivider()

            privacyFooter
        }
        .padding(OptionsMetrics.edgePadding)
        .frame(width: OptionsMetrics.width)
        // Stay transparent so the dropdown's glass material shows through the content.
        .background(Color.clear)
        .onAppear(perform: configureKeyboard)
        .task(id: store.items.count) { await store.refreshStorageByteCount() }
        #if !PASTEMIN_APP_STORE
        .onAppear { preferences.refreshAutomaticPasteAuthorization() }
        #endif
    }

    private var privacyFooter: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "checkmark.shield.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(.green)
                    .padding(.top, 1)
                Text(localized("privacy_local_history", "Clipboard history never leaves your Mac"))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                OptionsFooterButton(
                    row: .about,
                    title: localized("about", "About"),
                    selection: selection,
                    action: dismissThen(showAbout)
                )
                Spacer(minLength: 8)
                OptionsFooterButton(
                    row: .privacy,
                    title: localized("privacy_policy", "Privacy Policy"),
                    selection: selection,
                    action: dismissThen(showPrivacyPolicy)
                )
            }
            .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, OptionsMetrics.inset)
        .padding(.top, 6)
        .padding(.bottom, 8)
    }

    /// configureKeyboard(): Register rows in display order and bind their
    /// activation and adjustment actions.
    private func configureKeyboard() {
        var rows: [OptionsRow] = [
            .starred, .tagged, .regex, .clearCurrent, .clearHistory, .retention, .menuBar
        ]
        #if !PASTEMIN_APP_STORE
        rows.append(.automaticPaste)
        #endif
        rows.append(.shortcut)
        rows += [.storage, .purchases, .about, .privacy]
        selection.rows = rows
        // Keyboard activation follows the same dismissal rules as clicking.
        selection.activate = { row in
            switch row {
            // Filters change the history list after the dropdown closes.
            case .starred: dismissThen(model.toggleStarredFilter)()
            case .tagged: dismissThen(model.toggleTaggedFilter)()
            case .regex: dismissThen(model.toggleRegexSearch)()
            case .clearCurrent: dismissThen(clearCurrentClipboard)()
            case .clearHistory: dismissThen(clearHistory)()
            case .retention:
                NotificationCenter.default.post(name: .activateClipboardRetentionPicker, object: nil)
            case .menuBar: preferences.showInMenuBar.toggle()
            #if !PASTEMIN_APP_STORE
            case .automaticPaste: toggleAutomaticPaste()
            #endif
            case .shortcut:
                NotificationCenter.default.post(name: .activateClipboardShortcutRecorder, object: nil)
            case .storage: dismissThen(revealStorage)()
            case .purchases: dismissThen(showPurchases)()
            case .about: dismissThen(showAbout)()
            case .privacy: dismissThen(showPrivacyPolicy)()
            }
        }
        // Left and Right adjust controls without activating unrelated actions.
        selection.adjust = { row, delta in
            switch row {
            case .retention:
                // Left and Right step through the retention periods without opening the pop-up.
                let periods = RetentionPeriod.allCases
                guard let index = periods.firstIndex(of: preferences.retention) else { return }
                let target = min(max(index + delta, 0), periods.count - 1)
                preferences.retention = periods[target]
            case .menuBar: preferences.showInMenuBar = delta > 0
            #if !PASTEMIN_APP_STORE
            case .automaticPaste: setAutomaticPaste(delta > 0)
            #endif
            default: break
            }
        }
    }

    private func dismissThen(_ action: @escaping () -> Void) -> () -> Void {
        {
            dismiss()
            DispatchQueue.main.async(execute: action)
        }
    }

    #if !PASTEMIN_APP_STORE
    private func toggleAutomaticPaste() {
        setAutomaticPaste(!preferences.pasteAutomatically)
    }

    private func setAutomaticPaste(_ enabled: Bool) {
        preferences.pasteAutomatically = enabled
    }

    private var automaticPasteBinding: Binding<Bool> {
        Binding(
            get: { preferences.pasteAutomatically },
            set: { setAutomaticPaste($0) }
        )
    }

    private var automaticPasteDetail: String? {
        guard preferences.pasteAutomatically, !preferences.automaticPasteAuthorized else {
            return nil
        }
        return localized(
            "automatic_paste_access_needed",
            "macOS will ask for permission on first use"
        )
    }
    #endif

    private var localStorageDetail: String {
        let count = store.items.count == 1
            ? localizedFormat("stored_item_count_one", "%lld stored item", Int64(store.items.count))
            : localizedFormat("stored_item_count_many", "%lld stored items", Int64(store.items.count))
        guard let storageByteCount = store.storageByteCount else { return count }
        let size = ByteCountFormatter.string(fromByteCount: storageByteCount, countStyle: .file)
        return localizedFormat("stored_items_with_size", "%@, %@", count, size)
    }
}

/// Keeps menu labels and their translucent highlight unchanged while pressed.
private struct OptionsButtonStyle: ButtonStyle {
    /// makeBody(configuration:) returns the supplied button label without a
    /// pressed effect. The Button still handles activation normally.
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
    }
}

/// A compact footer link with shared pointer and keyboard selection.
private struct OptionsFooterButton: View {
    let row: OptionsRow
    let title: String
    @ObservedObject var selection: OptionsSelectionModel
    let action: () -> Void

    /// body keeps the link's accent color while selection adds a subtle backdrop.
    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Color.accentColor)
                .padding(.horizontal, 6)
                .frame(height: 24)
                .optionsHighlight(row: row, selection: selection)
        }
        .buttonStyle(OptionsButtonStyle())
    }
}

/// An action row with shared pointer and keyboard selection. Filter rows
/// also show their total stored item count and whether the filter is active.
private struct OptionsActionRow: View {
    let row: OptionsRow
    let title: String
    /// Nil for a plain action; a filter passes its item count, and zero stays hidden.
    var count: Int? = nil
    var shortcut: String? = nil
    var isOn = false
    @ObservedObject var selection: OptionsSelectionModel
    let action: () -> Void

    /// body shows an action and any filter status without recoloring on selection.
    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Text(title)
                    .foregroundStyle(Color.primary)
                Spacer(minLength: 8)
                // Hide absent or zero counts; let the capsule grow for larger
                // totals.
                if let count, count > 0 {
                    Text(count, format: .number)
                        .font(.system(size: 10, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(Color.secondary)
                        .fixedSize()
                        .padding(.horizontal, 6)
                        .frame(minWidth: 20, minHeight: 18)
                        .background(
                            Color.primary.opacity(0.07),
                            in: Capsule()
                        )
                }
                // Filter activation is independent of the highlighted menu row.
                if isOn {
                    Image(systemName: "checkmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                }
                if let shortcut {
                    Text(shortcut).foregroundStyle(.secondary)
                }
            }
            // Highlight the full row while keeping its label and status colors.
            .font(.system(size: 13))
            .padding(.horizontal, OptionsMetrics.inset)
            .frame(height: OptionsMetrics.actionRowHeight)
            .optionsHighlight(row: row, selection: selection)
        }
        // Keep the pressed appearance stable and expose filter status to VoiceOver.
        .buttonStyle(OptionsButtonStyle())
        .accessibilityAddTraits(.isButton)
        .accessibilityValue(filterDescription)
    }

    /// The count and state VoiceOver reads for a filter row; empty for a plain action.
    private var filterDescription: String {
        let state = isOn ? localized("on", "On") : localized("off", "Off")
        if let count { return "\(count.formatted()), " + state }
        return row == .regex ? state : ""
    }
}

private struct OptionsControlRow<Content: View>: View {
    let row: OptionsRow
    let title: String
    let detail: String?
    @ObservedObject var selection: OptionsSelectionModel
    let content: Content

    init(
        row: OptionsRow,
        title: String,
        detail: String? = nil,
        selection: OptionsSelectionModel,
        @ViewBuilder content: () -> Content
    ) {
        self.row = row
        self.title = title
        self.detail = detail
        self.selection = selection
        self.content = content()
    }

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13))
                if let detail {
                    Text(detail)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: 8)
            content
        }
        .padding(.horizontal, OptionsMetrics.inset)
        .frame(height: detail == nil ? OptionsMetrics.controlRowHeight : OptionsMetrics.detailRowHeight)
        .optionsHighlight(row: row, selection: selection)
    }
}

/// One translucent highlight for actions, controls and footer links, keeping the
/// glass visible during pointer hover and keyboard selection.
private struct OptionsHighlight: ViewModifier {
    let row: OptionsRow
    @ObservedObject var selection: OptionsSelectionModel

    /// body(content:) gives the supplied row a translucent selection background
    /// and routes pointer hover through the same model used by keyboard navigation.
    func body(content: Content) -> some View {
        content
            .background(
                selection.selection == row ? Color.primary.opacity(0.08) : Color.clear,
                in: RoundedRectangle(cornerRadius: OptionsMetrics.highlightRadius)
            )
            .contentShape(RoundedRectangle(cornerRadius: OptionsMetrics.highlightRadius))
            .onHover { hovering in selection.hover(row, hovering) }
    }
}

private extension View {
    /// optionsHighlight(row:selection:) connects the supplied row identifier and
    /// shared selection model to the menu's highlight and hover behavior.
    func optionsHighlight(row: OptionsRow, selection: OptionsSelectionModel) -> some View {
        modifier(OptionsHighlight(row: row, selection: selection))
    }
}

private struct OptionsDivider: View {
    var body: some View {
        Divider()
            .padding(.horizontal, OptionsMetrics.inset)
            .padding(.vertical, 6)
    }
}
