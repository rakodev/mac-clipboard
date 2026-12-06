import SwiftUI
import CoreGraphics
import ApplicationServices

struct ContentView: View {
    @ObservedObject var clipboardMonitor: ClipboardMonitor
    let host: any PopoverHost
    /// A copy kept in step with the host: Settings, where the hotkey changes, can be open beside the popover.
    @State private var isGlobalHotkeyUnavailable: Bool
    @State private var selectedItem: ClipboardItem?
    @State private var searchText = ""
    @State private var debouncedSearchText = ""
    @State private var searchDebounceTask: Task<Void, Never>?
    @State private var filterTask: Task<Void, Never>?
    @State private var computedFilteredItems: [ClipboardItem] = []
    @State private var selectedIndex: Int = 0
    @State private var showImageModal = false
    @State private var selectedFilter: FilterTab = .all
    @Namespace private var filterHighlight
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The one app the list is narrowed to, or nil for all of them. Deliberately not persisted and
    /// not a preference: `showPopover` rebuilds this view on every open, so the filter lasts as long
    /// as the popover does. A source filter that outlived the session would be a way to lose clips
    /// behind a setting nobody remembers turning on.
    @State private var sourceFilter: String?
    @State private var showClearConfirmation = false
    @State private var showDeleteAllConfirmation = false  // Second confirmation for delete all
    @State private var selectedItemIds: Set<UUID> = []  // For multi-selection
    /// Set while ⌘/⇧ arrows are growing the selection, nil at every other time. See
    /// `ClipboardSelectionExtension`.
    @State private var selectionAnchor: ClipboardSelectionExtension.Anchor?
    /// Whether the search field *should* have the keyboard. Plain `@State` rather than `@FocusState`
    /// because the search field is an `NSTextField` of the app's own (`ClipboardSearchField`); see
    /// there for why SwiftUI's could not be kept.
    @State private var isSearchFocused = false
    /// Whether the search field *does* have the keyboard, reported by the field itself. It lags
    /// `isSearchFocused` by a runloop pass or two on the way up, and that gap is where typed letters
    /// used to disappear: `handleKeyEvent` keeps claiming keys until this turns true.
    @State private var searchFieldHasKeyboard = false
    @FocusState private var isNoteFocused: Bool
    @State private var timeAgoCache: [UUID: String] = [:]
    @State private var editingNote: String = ""
    @State private var revealedSensitiveIds: Set<UUID> = []  // Temporarily revealed sensitive items
    @State private var loadingImageIds: Set<UUID> = []  // Images currently being loaded from disk
    /// Images whose text is being read right now. The recognition runs on `ClipboardMonitor`, so
    /// closing the popover mid-pass still lands the new row; this is only the spinner's state.
    @State private var recognizingImageIds: Set<UUID> = []
    @State private var loadedImages: [UUID: NSImage] = [:]  // Cache for lazy-loaded images
    @State private var showShortcuts: Bool = false
    @State private var isScrolledDown: Bool = false
    @State private var shouldResetSelectionAfterFilterChange = false
    @State private var isEditing = false
    @State private var editSource: ClipboardItem?
    @State private var editText: String = ""
    @State private var editDraftRestored = false
    @State private var showDiscardEditConfirmation = false
    @State private var actionStatus: ClipboardActionStatus?
    @State private var actionStatusTask: Task<Void, Never>?
    /// Held while the confirmation for a large split is on screen, so the alert acts on the plan the
    /// user was shown rather than on whatever the selection has become since.
    @State private var pendingSplitPlan: ClipboardTextSplit.Plan?
    @State private var showSplitConfirmation = false
    @State private var pendingSelectionId: UUID?
    @State private var keyFocusToken = 0
    @State private var editorFocusToken = 0
    @State private var editCaretOffset: Int?

    @ObservedObject private var permissionManager: PermissionManager
    @ObservedObject private var userPreferences: UserPreferencesManager

    init(clipboardMonitor: ClipboardMonitor, host: any PopoverHost, userPreferences: UserPreferencesManager = .shared) {
        self.clipboardMonitor = clipboardMonitor
        self.host = host
        self.permissionManager = host.permissionManager
        self.userPreferences = userPreferences
        _isGlobalHotkeyUnavailable = State(initialValue: host.isGlobalHotkeyUnavailable)
    }
    
    private var filteredItems: [ClipboardItem] {
        return computedFilteredItems
    }

    /// Compute filtered items on background thread to keep typing smooth
    private func recomputeFilteredItems() {
        filterTask?.cancel()

        let items = clipboardMonitor.clipboardHistory
        let filter = selectedFilter
        let searchQuery = debouncedSearchText
        let source = sourceFilter

        filterTask = Task.detached(priority: .userInitiated) {
            let filtered = ClipboardFilter.filteredItems(
                from: items,
                selectedFilter: filter,
                searchText: searchQuery,
                sourceBundleIdentifier: source
            )

            // Check if cancelled before updating UI
            let finalResult = filtered
            if !Task.isCancelled {
                await MainActor.run {
                    computedFilteredItems = finalResult
                }
            }
        }
    }
    
    private var dynamicHeight: CGFloat {
        // Get screen height and limit to reasonable size
        let screenHeight = NSScreen.main?.visibleFrame.height ?? 1000
        let maxAllowedHeight = screenHeight * 0.6 // Reduced to 60% for cleaner look

        let itemHeight: CGFloat = 41  // A row and the gap below it

        // Permission banner height (when shown)
        let permissionHeight: CGFloat = !permissionManager.isAccessibilityGranted ? 80 : 0

        // Hotkey conflict banner height (when shown)
        let hotkeyWarningHeight: CGFloat = isGlobalHotkeyUnavailable ? 58 : 0

        // Paused banner height (when shown)
        let capturePausedHeight: CGFloat = clipboardMonitor.isCapturePaused ? 52 : 0

        // The editor replaces the list and the preview, so give it as much room as the popover is
        // allowed to take. 259pt of preview pane is not somewhere anyone can edit text. The banners
        // are added on top rather than taken out of it, so the editor is the same size either way.
        if isEditing {
            return min(
                maxAllowedHeight,
                460 + permissionHeight + hotkeyWarningHeight + capturePausedHeight
            )
        }

        let baseHeight: CGFloat = 98  // Header, search, filters, and the list's padding

        // Calculate items to show based on available content
        let itemCount = filteredItems.count
        let minItemsToShow: Int = min(itemCount, 6)  // Show at least 6 items if available
        let maxItemsToShow = min(itemCount, 16)     // Max items for horizontal layout
        let itemsToShow = max(minItemsToShow, min(maxItemsToShow, itemCount))
        
        let listHeight = CGFloat(itemsToShow) * itemHeight

        // Post-save confirmation line (when shown)
        let actionStatusHeight: CGFloat = actionStatus == nil ? 0 : 22

        // Calculate total height (no additional preview height since it's now horizontal)
        let totalHeight = baseHeight + permissionHeight + hotkeyWarningHeight + capturePausedHeight
            + actionStatusHeight + listHeight

        // Set a minimum height to ensure preview is always visible
        // This is especially important when there's only 1 item
        let minimumHeight: CGFloat = 325  // Enough space for header + search + list + preview

        let finalHeight = max(minimumHeight, min(totalHeight, maxAllowedHeight))
        
        return finalHeight
    }
    
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            headerView
            if !permissionManager.isAccessibilityGranted {
                permissionBanner
            }
            if isGlobalHotkeyUnavailable {
                hotkeyConflictBanner
            }
            if clipboardMonitor.isCapturePaused {
                capturePausedBanner
            }
            if !isEditing {
                searchBarView
                filterPickerView

                if let actionStatus {
                    ClipboardActionStatusBanner(status: actionStatus)
                }
            }

            if isEditing, let editSource {
                ClipboardTextEditorView(
                    source: editSource,
                    text: $editText,
                    focusToken: editorFocusToken,
                    caretOffset: editCaretOffset,
                    isRestoredDraft: editDraftRestored,
                    canSave: canSaveEdit,
                    onCancel: requestCancelEdit,
                    onSave: { saveEdit(thenPaste: false) },
                    onSaveAndPaste: { saveEdit(thenPaste: true) }
                )
            } else if showShortcuts {
                ShortcutReferenceView(globalHotkey: userPreferences.globalHotkey.compactDisplayString)
            } else if filteredItems.isEmpty {
                ClipboardEmptyStateView(
                    selectedFilter: selectedFilter,
                    isCapturePaused: clipboardMonitor.isCapturePaused,
                    hotkey: userPreferences.hotKeyEnabled && !isGlobalHotkeyUnavailable
                        ? userPreferences.globalHotkey.compactDisplayString : nil
                )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                // One list whatever the selection: rebuilding it in another branch left the scroll-to-top button showing.
                HStack(spacing: 0) {
                    clipboardListView
                        .frame(width: selectedItem == nil ? nil : 260)
                    if let selectedItem = selectedItem {
                        Divider()
                        ClipboardCompactPreviewView(
                            item: selectedItem,
                            isRevealed: revealedSensitiveIds.contains(selectedItem.id),
                            loadedImage: loadedImages[selectedItem.id],
                            isLoadingImage: loadingImageIds.contains(selectedItem.id),
                            editingNote: $editingNote,
                            isNoteFocused: $isNoteFocused,
                            showImageModal: $showImageModal,
                            onPaste: {
                                pasteItem(selectedItem)
                            },
                            onPastePlain: {
                                pasteItem(selectedItem, asPlainText: true)
                            },
                            onToggleFavorite: {
                                clipboardMonitor.toggleFavorite(selectedItem)
                                if var updatedItem = self.selectedItem {
                                    updatedItem.isFavorite.toggle()
                                    self.selectedItem = updatedItem
                                }
                            },
                            onToggleSensitive: {
                                clipboardMonitor.toggleSensitive(selectedItem)
                                if var updatedItem = self.selectedItem {
                                    updatedItem.isSensitive.toggle()
                                    if updatedItem.isAutoSensitive || updatedItem.isPasswordLike {
                                        updatedItem.isManuallyUnsensitive = !updatedItem.isSensitive
                                    }
                                    self.selectedItem = updatedItem
                                }
                            },
                            onToggleReveal: {
                                if revealedSensitiveIds.contains(selectedItem.id) {
                                    revealedSensitiveIds.remove(selectedItem.id)
                                } else {
                                    revealedSensitiveIds.insert(selectedItem.id)
                                }
                            },
                            onReveal: {
                                revealedSensitiveIds.insert(selectedItem.id)
                            },
                            onLoadImage: {
                                loadLazyImage(selectedItem)
                            },
                            canRecognizeText: recognizeTextPlan != nil,
                            isRecognizingText: recognizingImageIds.contains(selectedItem.id),
                            onRecognizeText: {
                                recognizeSelectedItemText()
                            },
                            onSaveNote: {
                                saveNote(for: selectedItem)
                            },
                            onEdit: { caretOffset in
                                beginEditing(caretOffset: caretOffset)
                            },
                            onSearchSource: { bundleIdentifier in
                                setSourceFilter(bundleIdentifier)
                            },
                            onReleaseKeyboard: {
                                keyFocusToken += 1
                            }
                        )
                            .frame(width: 259)
                            .id(selectedItem.id)
                    }
                }
            }
        }
        .frame(width: 520, height: dynamicHeight, alignment: .top)
        .background(Color(NSColor.windowBackgroundColor))
        .onAppear {
            // Initialize time cache when popover opens
            initializeTimeCache()

            // Pick up an edit a previous close interrupted, before anything moves the selection.
            restoreEditDraftIfNeeded()

            // Initialize filtered items immediately
            computedFilteredItems = clipboardMonitor.clipboardHistory
            recomputeFilteredItems()

            // Ensure we have items and properly select the first one
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                if !isEditing, !filteredItems.isEmpty {
                    selectedIndex = 0
                    updateSelectedItem()
                }
                // Update popover size after selection is set
                updatePopoverSize()
            }
        }
        .onDisappear {
            // Save any pending note when popover closes
            saveCurrentNote()
            // Cancel any pending tasks
            searchDebounceTask?.cancel()
            filterTask?.cancel()
            actionStatusTask?.cancel()
            // Clear revealed sensitive items when popover closes
            revealedSensitiveIds.removeAll()
        }
        .onReceive(host.isGlobalHotkeyUnavailablePublisher) { isGlobalHotkeyUnavailable = $0 }
        .onChange(of: editText) { newValue in
            // Mirror every keystroke into the controller's draft. This view does not survive the
            // popover closing, and the draft has to.
            host.editDraft.update(text: newValue)
        }
        .onChange(of: searchText) { newValue in
            // Debounce search to keep typing smooth
            searchDebounceTask?.cancel()

            // Immediate update when clearing search (no delay needed)
            if newValue.isEmpty {
                debouncedSearchText = ""
                recomputeFilteredItems()
                return
            }

            searchDebounceTask = Task {
                // Short, because the filtering itself already runs off the main thread: this only
                // stops a burst of keystrokes starting a task each. 300ms read as the search lagging
                // behind the typing.
                try? await Task.sleep(nanoseconds: 120_000_000)
                if !Task.isCancelled {
                    await MainActor.run {
                        debouncedSearchText = newValue
                        recomputeFilteredItems()
                    }
                }
            }
        }
        .onChange(of: dynamicHeight) { newHeight in
            updatePopoverSize()
        }
        .onChange(of: computedFilteredItems) { newItems in
            // A specific row was asked for (a saved edit, or the item an edit was cancelled on).
            // Checked before the filter reset below, which would otherwise jump back to the top.
            if let wanted = pendingSelectionId,
               let index = newItems.firstIndex(where: { $0.id == wanted }) {
                pendingSelectionId = nil
                shouldResetSelectionAfterFilterChange = false
                clearMultiSelection()
                selectedIndex = index
                selectedItem = newItems[index]
                updatePopoverSize()
                return
            }

            if shouldResetSelectionAfterFilterChange {
                shouldResetSelectionAfterFilterChange = false
                selectedIndex = 0
                clearMultiSelection()
                updateSelectedItem()
            } else if let currentItem = selectedItem,
               let newIndex = newItems.firstIndex(where: { $0.id == currentItem.id }) {
                // Try to preserve the currently selected item
                selectedIndex = newIndex
                // Update selectedItem with fresh data (e.g., toggled isSensitive/isFavorite)
                selectedItem = newItems[newIndex]
            } else {
                // Item no longer in filtered list (e.g., un-favorited while on Favorites tab)
                selectedIndex = 0
                updateSelectedItem()
            }
            // Update size when items change
            updatePopoverSize()
        }
        .onChange(of: selectedFilter) { _ in
            // Dismiss shortcuts view when switching tabs
            showShortcuts = false
            shouldResetSelectionAfterFilterChange = true
            selectedIndex = 0
            selectedItem = nil
            clearMultiSelection()
            isScrolledDown = false
            // Recompute when filter tab changes
            recomputeFilteredItems()
        }
        .onChange(of: sourceFilter) { _ in
            // Narrowing to one app changes what the list holds exactly as switching tabs does, so
            // it resets the same state. Every writer goes through `setSourceFilter`, and the reset
            // lives here rather than there so neither entry point can skip it.
            showShortcuts = false
            shouldResetSelectionAfterFilterChange = true
            selectedIndex = 0
            selectedItem = nil
            clearMultiSelection()
            isScrolledDown = false
            recomputeFilteredItems()
        }
        .onChange(of: clipboardMonitor.clipboardHistory) { _ in
            // Give anything that just arrived a relative time, or it renders as "unknown"
            cacheTimeAgoForNewItems()
            // Recompute when clipboard history changes
            recomputeFilteredItems()
            // Reset selection if needed
            if !filteredItems.isEmpty && selectedIndex >= filteredItems.count {
                selectedIndex = 0
                updateSelectedItem()
            }
        }
        .background(KeyEventHandler(focusToken: keyFocusToken) { keyEvent in
            handleKeyEvent(keyEvent)
        })
        .alert("Discard changes?", isPresented: $showDiscardEditConfirmation) {
            Button("Keep Editing", role: .cancel) {
                focusEditor()
            }
            Button("Discard", role: .destructive) {
                endEditing(selecting: editSource?.id)
            }
        } message: {
            Text("Your edit has not been saved as a new item yet.")
        }
        .alert(
            ClipboardTextSplitContent.confirmationTitle(pieceCount: pendingSplitPlan?.pieceCount ?? 0),
            isPresented: $showSplitConfirmation,
            presenting: pendingSplitPlan
        ) { plan in
            Button("Cancel", role: .cancel) { pendingSplitPlan = nil }
            Button(ClipboardTextSplitContent.confirmButtonTitle(pieceCount: plan.pieceCount)) {
                pendingSplitPlan = nil
                performSplit(plan)
            }
        } message: { plan in
            Text(ClipboardTextSplitContent.confirmationMessage(
                pieceCount: plan.pieceCount,
                historyLimit: userPreferences.maxClipboardItems
            ))
        }
        .clipboardDeletionConfirmation(
            selectedItem: selectedItem,
            selectedItemIds: $selectedItemIds,
            // Only what Clear History will actually remove, so the count is not a promise the
            // confirmation cannot keep: favorites stay.
            itemCount: clipboardMonitor.clipboardHistory.lazy.filter { !$0.isFavorite }.count,
            showDeleteConfirmation: $showClearConfirmation,
            showDeleteAllConfirmation: $showDeleteAllConfirmation,
            onDeleteCurrent: { item in
                clipboardMonitor.deleteItems(withIds: [item.id])
            },
            onDeleteSelected: { ids in
                clipboardMonitor.deleteItems(withIds: ids)
                selectionAnchor = nil
            },
            onDeleteAll: {
                clipboardMonitor.clearHistory()
            }
        )
    }

    private var permissionBanner: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundColor(.orange)
            VStack(alignment: .leading, spacing: 4) {
                permissionMessage

                if let repairFailureMessage = permissionManager.repairFailureMessage {
                    Text("Repair failed: \(repairFailureMessage). Remove MacClipboard from the Accessibility list with the “−” button, then add it again.")
                        .font(.caption2)
                        .foregroundColor(.orange)
                }

                HStack(spacing: 8) {
                    Button("Open Settings") {
                        permissionManager.openAccessibilitySettings()
                    }
                    .buttonStyle(.borderless)
                    Button("Retry") {
                        permissionManager.refreshPermission()
                    }
                    .buttonStyle(.borderless)

                    switch permissionManager.diagnosis {
                    case .conflictingCopies:
                        Button("Show Copies") {
                            permissionManager.revealConflictingCopies()
                        }
                        .buttonStyle(.borderless)
                        .help("Reveal the other installed copies of MacClipboard in Finder")

                    case .updatedInPlace:
                        Button("Restart MacClipboard") {
                            permissionManager.relaunchAfterUpdate()
                        }
                        .buttonStyle(.borderless)
                        .help("Quit this copy and start the updated one, which macOS accepts again")

                    case .staleRecord:
                        Button(permissionManager.isRepairing ? "Repairing…" : "Repair") {
                            permissionManager.repairPermission()
                        }
                        .buttonStyle(.borderless)
                        .disabled(permissionManager.isRepairing)
                        .help("Remove the stale Accessibility entry for MacClipboard and request permission again")

                    case .notGranted:
                        Button("Force Reset") {
                            permissionManager.forcePermissionPrompt()
                        }
                        .buttonStyle(.borderless)
                        .help("Force macOS to show accessibility permission prompt")
                    }
                }
            }
            Spacer()
        }
        .padding(8)
        .background(Color.orange.opacity(0.12))
        .overlay(Divider(), alignment: .bottom)
    }

    /// What the banner says. Each case needs a different fix, and naming the wrong one sends the
    /// user to System Settings to switch on something that is already on.
    @ViewBuilder
    private var permissionMessage: some View {
        if permissionManager.cannotHoldGrant {
            // An ad hoc signature is the whole problem, so every other message here is a dead
            // end: the grant would be gone again after the next build. Only reachable in
            // development, so it is deliberately not localised.
            Text("This build cannot keep Accessibility permission")
                .font(.caption).bold()
            Text("It is ad hoc signed, so macOS pins any grant to this exact binary and the next build invalidates it. Run ./run.sh and use the copy it installs in ~/Applications, which is signed with the persistent dev certificate.")
                .font(.caption2)
                .foregroundColor(.secondary)
        } else {
            switch permissionManager.diagnosis {
            case .conflictingCopies(let copies):
                // Any grant that exists belongs to one specific copy, and it may well be one
                // of the others. A reset here would only move the problem across, so name the
                // real cause instead of asking the user to switch something on again.
                Text("More than one copy of MacClipboard is installed")
                    .font(.caption).bold()
                Text("macOS gives Accessibility access to one specific copy of an app, so a permission granted to another copy does not apply here. Keep a single copy in Applications and remove \(copies.map(\.displayPath).joined(separator: ", ")). You can still copy items.")
                    .font(.caption2)
                    .foregroundColor(.secondary)

            case .updatedInPlace:
                // The grant is fine and belongs to the new binary. This process is the stale
                // one, so the only thing to fix is that it is still running.
                Text("MacClipboard was updated and needs to restart")
                    .font(.caption).bold()
                Text("The app was replaced on disk while this copy kept running, so macOS no longer accepts it for Accessibility. Restarting restores auto‑paste and the hotkey. Nothing needs changing in System Settings. You can still copy items.")
                    .font(.caption2)
                    .foregroundColor(.secondary)

            case .staleRecord:
                // Telling the user to switch the app on is useless here: it already looks
                // switched on. The record has to be deleted and recreated instead.
                Text("Accessibility permission stopped working")
                    .font(.caption).bold()
                if BuildInfo.isDevBuild {
                    // A dev build is never updated by Homebrew, so "after an update" would be a
                    // false lead. What does happen is that another locally built copy claimed the
                    // same bundle id, which is what `./run.sh --reset-permissions` clears up.
                    Text("macOS refuses this dev copy while still showing it as enabled, usually because another locally built copy claimed the same bundle id. Run ./run.sh --reset-permissions, or use Repair, then grant access once more. You can still copy items.")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                } else {
                    Text("MacClipboard may still show as enabled in System Settings while macOS refuses it, usually after an update. Repair removes the stale entry and asks again. You can still copy items.")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }

            case .notGranted:
                Text("Accessibility permission required for auto‑paste")
                    .font(.caption).bold()
                Text("Enable MacClipboard in System Settings > Privacy & Security > Accessibility. You can still copy items.")
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }
        }
    }

    private var hotkeyConflictBanner: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "keyboard.badge.ellipsis")
                .foregroundColor(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text("Global hotkey \(userPreferences.globalHotkey.displayString) is unavailable")
                    .font(.caption).bold()
                Text("Another app registered it first. Click the menu bar icon to open MacClipboard, or record a different shortcut in Settings.")
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }
            Spacer()
        }
        .padding(8)
        .background(Color.orange.opacity(0.12))
        .overlay(Divider(), alignment: .bottom)
    }

    /// Says the history stopped growing on purpose.
    ///
    /// Without it a paused app is indistinguishable from a broken one: nothing new appears, and
    /// the list a user is looking at is the same list either way. Deliberately not styled as a
    /// warning, because this is a state the user asked for.
    private var capturePausedBanner: some View {
        HStack(alignment: .center, spacing: 8) {
            Image(systemName: "pause.circle.fill")
                .foregroundColor(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text("Clipboard capture is paused")
                    .font(.caption).bold()
                Text("New copies are not being saved. Everything already in your history is still here.")
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }
            Spacer()
            Button("Resume") {
                clipboardMonitor.toggleCapturePaused()
            }
            .buttonStyle(.borderless)
        }
        .padding(8)
        .background(Color.secondary.opacity(0.12))
        .overlay(Divider(), alignment: .bottom)
    }

    private var headerView: some View {
        HStack {
            ProjectTitleLink()

            // Only dev builds are badged here: a "Release" badge on every popover would be
            // noise. The Settings footer names the channel either way.
            if BuildInfo.isDevBuild {
                BuildChannelBadge()
            }

            Spacer()

            HStack(spacing: 2) {
                HeaderIconButton(
                    systemName: clipboardMonitor.isCapturePaused ? "play.circle" : "pause.circle",
                    isActive: clipboardMonitor.isCapturePaused,
                    label: clipboardMonitor.isCapturePaused ? "Resume Capture" : "Pause Capture",
                    help: clipboardMonitor.isCapturePaused
                        ? "Resume capture and start saving new copies again"
                        : "Pause capture: new copies are not saved until you resume. Your history is kept."
                ) {
                    clipboardMonitor.toggleCapturePaused()
                }
                HeaderIconButton(systemName: "keyboard", isActive: showShortcuts, label: "Keyboard Shortcuts", help: "Keyboard Shortcuts (⌘/)") {
                    showShortcuts.toggle()
                }
                HeaderIconButton(systemName: "gearshape", label: "Settings", help: "Settings") {
                    host.showSettings()
                }
                HeaderIconButton(systemName: "trash", label: "Clear History", help: "Clear History") {
                    showClearConfirmation = true
                }
                HeaderIconButton(systemName: "xmark", label: "Close", help: "Close") {
                    host.hidePopover()
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 8)
        .padding(.bottom, 4)
        .background(Color(NSColor.controlBackgroundColor))
    }

    private var searchBarView: some View {
        HStack {
            Image(systemName: "magnifyingglass")
                .foregroundColor(.secondary)
            
            ClipboardSearchField(
                text: $searchText,
                placeholder: "Search clipboard... (or just start typing)",
                isFocused: isSearchFocused
            ) { hasKeyboard in
                searchFieldHasKeyboard = hasKeyboard
                // A click into the field, or anything that takes the keyboard away from it, decides
                // this as much as the key handler does, so what the app wants follows what happened.
                isSearchFocused = hasKeyboard
            }

            sourceFilterMenu
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(Color(NSColor.controlBackgroundColor))
    }

    /// The apps that actually have something in the list, which is the only set worth offering.
    ///
    /// Read off the current tab rather than off the whole history, so the menu never offers an app
    /// that would leave the list empty, and deliberately *before* the source filter and the search
    /// are applied, or picking an app would empty the menu that picked it.
    ///
    /// Cheap enough to be a computed property: a set of a handful of identifiers over at most a
    /// thousand items, and every name behind it is a dictionary hit in `ClipboardSourceAppCatalog`.
    private var sourceAppsInList: [ClipboardSourceApp] {
        let identifiers = Set(
            ClipboardFilter.filteredItems(
                from: clipboardMonitor.clipboardHistory,
                selectedFilter: selectedFilter,
                searchText: ""
            ).compactMap { $0.sourceBundleIdentifier }
        )

        return identifiers
            .map { ClipboardSourceAppCatalog.app(for: $0) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// Picking one app out of the ones present, from the search bar.
    ///
    /// A menu rather than a row of app tabs: the set is different on every Mac and grows with the
    /// history, so tabs would either wrap or truncate, and a menu bar app pays for every pixel. It
    /// collapses to a single icon-width button, and it is not drawn at all until something in the
    /// list has a source to filter by, so a history from before this shipped costs nothing.
    @ViewBuilder private var sourceFilterMenu: some View {
        let apps = sourceAppsInList

        if !apps.isEmpty {
            Menu {
                Button {
                    setSourceFilter(nil)
                } label: {
                    // A tick would be the Mac convention, but `Menu` gives no control over the
                    // selection mark, so the state is carried by the button in the search bar.
                    Text("All Apps")
                }

                Divider()

                ForEach(apps, id: \.bundleIdentifier) { app in
                    Button {
                        setSourceFilter(app.bundleIdentifier)
                    } label: {
                        Text(app.name)
                        if let icon = ClipboardSourceAppCatalog.icon(for: app.bundleIdentifier) {
                            Image(nsImage: icon)
                        }
                    }
                }
            } label: {
                if let sourceFilter, let icon = ClipboardSourceAppCatalog.icon(for: sourceFilter) {
                    Image(nsImage: icon)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 12, height: 12)
                } else {
                    Image(systemName: sourceFilter == nil ? "app.dashed" : "questionmark.app.dashed")
                        .foregroundColor(sourceFilter == nil ? .secondary : .accentColor)
                }
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel(sourceFilterLabel)
            .help(sourceFilterLabel)
        }
    }

    private var sourceFilterLabel: String {
        guard let sourceFilter else {
            return L10n.string("Show clips from one app", comment: "Tooltip for the source app filter when it is off")
        }
        return String(
            format: L10n.string("Showing clips from %@ only. Choose All Apps to stop.", comment: "Tooltip for the active source app filter"),
            ClipboardSourceAppCatalog.app(for: sourceFilter).name
        )
    }

    private var filterPickerView: some View {
        HStack(spacing: 4) {
            ForEach(FilterTab.allCases, id: \.self) { tab in
                FilterPill(
                    tab: tab,
                    count: clipboardMonitor.clipboardHistory.lazy.filter(tab.includes).count,
                    isSelected: selectedFilter == tab,
                    highlight: filterHighlight
                ) {
                    selectedFilter = tab
                }
            }
            Spacer(minLength: 0)
        }
        .animation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.8), value: selectedFilter)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Clipboard Filter")
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
    }

    private var clipboardListView: some View {
        // Worked out once per rebuild rather than per row: every row's context menu describes the
        // same selection, and the plans carry the joined text and the pieces.
        let plan = mergePlan
        let mergeActionTitle = ClipboardMergedCopyContent.actionTitle(for: plan)
        let splitPlan = self.splitPlan
        let splitActionTitle = ClipboardTextSplitContent.actionTitle(for: splitPlan)

        return ScrollViewReader { proxy in
            ZStack(alignment: .bottomTrailing) {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(Array(filteredItems.enumerated()), id: \.element.id) { index, item in
                            ClipboardItemRow(
                                item: item,
                                isSelected: selectedIndex == index,
                                isMultiSelected: selectedItemIds.contains(item.id),
                                isRevealed: revealedSensitiveIds.contains(item.id),
                                onSelect: {
                                    selectedIndex = index
                                    clearMultiSelection()  // A plain click starts over
                                    updateSelectedItem()
                                },
                                onCopy: {
                                    pasteItem(item)
                                },
                                onToggleFavorite: {
                                    clipboardMonitor.toggleFavorite(item)
                                },
                                onToggleMultiSelect: {
                                    if selectedItemIds.contains(item.id) {
                                        selectedItemIds.remove(item.id)
                                    } else {
                                        selectedItemIds.insert(item.id)
                                    }
                                    // A ⌘-click ends whatever run of arrows was going, so the next
                                    // ⌘↓ grows from the cursor and keeps this click.
                                    endSelectionRun()
                                },
                                onToggleReveal: {
                                    if revealedSensitiveIds.contains(item.id) {
                                        revealedSensitiveIds.remove(item.id)
                                    } else {
                                        revealedSensitiveIds.insert(item.id)
                                    }
                                },
                                timeAgoText: timeAgoText(for: item),
                                mergeActionTitle: mergeActionTitle,
                                canCopyMerged: plan != nil,
                                onCopyMerged: { copyMergedSelection() },
                                splitActionTitle: splitActionTitle,
                                canSplit: splitPlan != nil,
                                onSplit: { splitSelectedItem() }
                            )
                            .id(item.id)
                            .onAppear {
                                if index == 0 { isScrolledDown = false }
                            }
                            .onDisappear {
                                if index == 0 { isScrolledDown = true }
                            }
                        }
                    }
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 4)
                .frame(maxWidth: .infinity)
                // Rebuilt when the search settles, never per keystroke: this identity throws the
                // whole scroll view away and builds it again, and doing that on every letter is what
                // made typing feel heavy on a long history.
                .id("listview-\(debouncedSearchText)-\(selectedFilter.rawValue)")
                .onChange(of: selectedIndex) { newIndex in
                    withAnimation(.easeInOut(duration: 0.2)) {
                        if newIndex < filteredItems.count {
                            proxy.scrollTo(filteredItems[newIndex].id, anchor: .center)
                        }
                    }
                }

                if isScrolledDown {
                    Button(action: {
                        endSelectionRun()
                        selectedIndex = 0
                        updateSelectedItem()
                        if !filteredItems.isEmpty {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                proxy.scrollTo(filteredItems[0].id, anchor: .top)
                            }
                        }
                    }) {
                        Image(systemName: "arrow.up.circle.fill")
                            .font(.system(size: 22))
                            .foregroundColor(.accentColor)
                            .background(Circle().fill(Color(NSColor.windowBackgroundColor)).padding(2))
                            .shadow(color: .black.opacity(0.2), radius: 2, y: 1)
                    }
                    .buttonStyle(PlainButtonStyle())
                    .accessibilityLabel("Scroll to top")
                    .padding(6)
                    .help("Scroll to top (⌥↑)")
                }
            }
        }
    }
    
    private func saveNote(for item: ClipboardItem) {
        let trimmedNote = editingNote.trimmingCharacters(in: .whitespacesAndNewlines)
        let noteToSave = trimmedNote.isEmpty ? nil : trimmedNote

        // Only save if note actually changed
        if noteToSave != item.note {
            clipboardMonitor.updateNote(item, note: noteToSave)
        }
    }
    
    // MARK: - Editing a Copy

    /// Text only, and only when it is actually on screen. Editing a masked item would be editing
    /// blind, and it would write the secret into a new row the user never got to read.
    private var canEditSelectedItem: Bool {
        guard let item = selectedItem, item.type == .text else { return false }
        return !item.isSensitive || revealedSensitiveIds.contains(item.id)
    }

    private var canSaveEdit: Bool {
        guard let editSource else { return false }
        return ClipboardTextEdit.intent(newText: editText, sourceText: editSource.fullText) == .save
    }

    /// `caretOffset` is a UTF-16 offset into the item's text, from a click in the preview. Nil (the
    /// pencil, or ⌘E) starts at the beginning.
    private func beginEditing(caretOffset: Int?) {
        guard canEditSelectedItem, let item = selectedItem else { return }

        saveCurrentNote()
        unfocusSearch()
        isNoteFocused = false
        showShortcuts = false
        clearActionStatus()

        editSource = item
        editText = item.fullText
        editDraftRestored = false
        isEditing = true
        host.editDraft.begin(source: item, text: item.fullText)
        editCaretOffset = caretOffset ?? 0
        editorFocusToken += 1
    }

    /// Picks up an edit that closing the popover interrupted. The draft lives on the controller
    /// precisely because this view is rebuilt from scratch on every open.
    private func restoreEditDraftIfNeeded() {
        guard let draft = host.editDraft.draft, draft.isDirty else {
            host.editDraft.clear()
            return
        }

        editSource = draft.source
        editText = draft.text
        editDraftRestored = true
        isEditing = true
        // Line the list up behind the editor, so cancelling lands back on the item being edited.
        pendingSelectionId = draft.source.id
        editCaretOffset = nil
        editorFocusToken += 1
    }

    /// Puts the keyboard back in the editor without moving the caret, after the discard alert.
    private func focusEditor() {
        editCaretOffset = nil
        editorFocusToken += 1
    }

    private func requestCancelEdit() {
        guard let editSource else {
            endEditing(selecting: nil)
            return
        }

        if editText != editSource.fullText {
            showDiscardEditConfirmation = true
            return
        }

        endEditing(selecting: editSource.id)
    }

    private func endEditing(selecting id: UUID?) {
        host.editDraft.clear()
        isEditing = false
        editSource = nil
        editText = ""
        editDraftRestored = false
        editCaretOffset = nil

        // The editor held first responder and nothing hands it back when it disappears, so the
        // key handler has to take it, or arrows and Enter stay dead for the rest of the session.
        keyFocusToken += 1

        if let id {
            selectItem(withId: id)
        }
    }

    private func saveEdit(thenPaste: Bool) {
        guard let editSource else { return }

        switch clipboardMonitor.saveEditedText(editText, basedOn: editSource) {
        case .empty, .unchanged:
            // Both buttons are disabled in these cases; nothing to do if one is triggered anyway.
            return
        case .saved(let id):
            finishSave(id: id, status: .savedNew, thenPaste: thenPaste)
        case .alreadyInHistory(let id):
            finishSave(id: id, status: .alreadyInHistory, thenPaste: thenPaste)
        }
    }

    private func finishSave(id: UUID, status: ClipboardActionStatus, thenPaste: Bool) {
        endEditing(selecting: nil)

        if thenPaste, let saved = clipboardMonitor.clipboardHistory.first(where: { $0.id == id }) {
            pasteItem(saved)
            return
        }

        revealWrittenItem(withId: id)
        showActionStatus(status)
    }

    /// Selects the row an action just wrote, whatever tab or search the user was on.
    ///
    /// A write that lands outside the current filter looks like a write that did nothing. The All
    /// tab shows every item, hidden ones included, which is what a masked result needs: both the
    /// editor and Copy Merged can only gain masking, so either can produce a row that the Hidden
    /// tab is the only other place to find.
    ///
    /// The source filter is checked with the rest and cleared with them, and it is the one every
    /// write here trips: an edit, a merge, a split and text read from an image all have no source,
    /// so a list narrowed to an app can never contain what they just wrote.
    private func revealWrittenItem(withId id: UUID) {
        guard let written = clipboardMonitor.clipboardHistory.first(where: { $0.id == id }) else { return }

        let isVisible = !ClipboardFilter.filteredItems(
            from: [written],
            selectedFilter: selectedFilter,
            searchText: searchText,
            sourceBundleIdentifier: sourceFilter
        ).isEmpty

        if !isVisible {
            searchText = ""
            debouncedSearchText = ""
            selectedFilter = .all
            sourceFilter = nil
        }

        selectItem(withId: id)
    }

    /// Narrows the list to one app, or widens it back to all of them.
    ///
    /// The one writer of `sourceFilter`, from the menu in the search bar and from the preview's
    /// source button, so the selection reset that a changed list needs cannot be forgotten by one
    /// of them. Exact, unlike typing the app's name into the search: that is a find over everything
    /// a row shows and will also turn up clips that merely mention the word.
    private func setSourceFilter(_ bundleIdentifier: String?) {
        sourceFilter = bundleIdentifier
    }

    // MARK: - Merging a Selection

    /// What ⌘M and the row's context menu would do right now, or nil when the selection cannot be
    /// merged. Read off `filteredItems` rather than off `selectedItemIds`, so the join order is the
    /// order on screen.
    private var mergePlan: ClipboardMergedCopy.Plan? {
        ClipboardMergedCopy.plan(forSelectionIn: filteredItems, selectedIds: selectedItemIds)
    }

    // MARK: - Splitting an Item

    /// What ⌘⇧M and the row's context menu would do right now, or nil when there is nothing to
    /// split. Worked out from the cursor's item, as ⌘E is, not from the clicked row: computing it
    /// per row would mean scanning every visible clip's text on every rebuild, and a clip can be
    /// megabytes.
    ///
    /// A multi-selection belongs to Copy Merged, so the two actions are never both offered: with two
    /// or more rows ⌘-clicked, ⌘M is the one that applies.
    private var splitPlan: ClipboardTextSplit.Plan? {
        guard selectedItemIds.count < 2 else { return nil }
        return ClipboardTextSplit.plan(for: selectedItem)
    }

    /// Returns false when there was nothing to split, so the key can fall through unclaimed.
    @discardableResult
    private func splitSelectedItem() -> Bool {
        guard let plan = splitPlan else { return false }

        guard !plan.needsConfirmation else {
            pendingSplitPlan = plan
            showSplitConfirmation = true
            return true
        }

        performSplit(plan)
        return true
    }

    private func performSplit(_ plan: ClipboardTextSplit.Plan) {
        let outcome = clipboardMonitor.splitIntoItems(plan)

        // The list means something else now: the source has been pushed down by everything the
        // split added, so a ⌘-click made before it is a highlight on a row that has moved.
        clearMultiSelection()

        if let id = outcome.topItemId {
            revealWrittenItem(withId: id)
        }
        showActionStatus(.split(count: plan.pieceCount, moved: outcome.movedCount))
    }

    // MARK: - Reading the Text in an Image

    /// What ⌘R and the preview's button would do right now, or nil when there is nothing to read:
    /// anything that is not an image, and an image that is still masked.
    private var recognizeTextPlan: ClipboardImageTextRecognition.Plan? {
        guard let selectedItem else { return nil }
        return ClipboardImageTextRecognition.plan(
            for: selectedItem,
            isRevealed: revealedSensitiveIds.contains(selectedItem.id)
        )
    }

    /// Returns false when there is nothing to read, so the key can fall through unclaimed.
    @discardableResult
    private func recognizeSelectedItemText() -> Bool {
        guard let plan = recognizeTextPlan else { return false }
        // A second ⌘R while the first pass is still running would read the same image twice and
        // deduplicate down to one row, having spent the work twice.
        guard !recognizingImageIds.contains(plan.itemId) else { return true }

        recognizingImageIds.insert(plan.itemId)
        clipboardMonitor.recognizeText(plan) { outcome in
            recognizingImageIds.remove(plan.itemId)

            switch outcome {
            case .recognized(let id, let lineCount):
                revealWrittenItem(withId: id)
                showActionStatus(.recognizedText(lines: lineCount))
            case .alreadyInHistory(let id):
                revealWrittenItem(withId: id)
                showActionStatus(.alreadyInHistory)
            case .noTextFound:
                showActionStatus(.noTextRecognized)
            case .failed:
                showActionStatus(.textRecognitionFailed)
            }
        }
        return true
    }

    /// Returns false when there was nothing to merge, so the key can fall through unclaimed.
    @discardableResult
    private func copyMergedSelection() -> Bool {
        guard let plan = mergePlan else { return false }

        let outcome = clipboardMonitor.copyMerged(plan)
        // The selection has been spent. Leaving it highlighted would invite a second ⌘M that
        // silently does nothing, the join already being the item at the top.
        clearMultiSelection()

        switch outcome {
        case .merged(let id):
            revealWrittenItem(withId: id)
            showActionStatus(.merged(count: plan.mergedCount, skipped: plan.skippedCount))
        case .alreadyInHistory(let id):
            revealWrittenItem(withId: id)
            showActionStatus(.alreadyInHistory)
        }

        return true
    }

    /// Selects `id` if it is in the list already, otherwise leaves it pending for the next
    /// recompute. Saving changes the history, and filtering it again is asynchronous.
    private func selectItem(withId id: UUID) {
        if let index = filteredItems.firstIndex(where: { $0.id == id }) {
            pendingSelectionId = nil
            selectedIndex = index
            selectedItem = filteredItems[index]
        } else {
            pendingSelectionId = id
        }
    }

    private func showActionStatus(_ status: ClipboardActionStatus) {
        actionStatusTask?.cancel()
        actionStatus = status
        actionStatusTask = Task {
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run { actionStatus = nil }
        }
    }

    private func clearActionStatus() {
        actionStatusTask?.cancel()
        actionStatusTask = nil
        actionStatus = nil
    }

    // MARK: - Navigation Functions

    /// Drops the multi-selection and the run that was growing it. Everything that makes the list
    /// mean something else goes through here, so the two can never disagree.
    private func clearMultiSelection() {
        selectedItemIds.removeAll()
        selectionAnchor = nil
    }

    private func navigateUp() {
        // Always navigate, unfocus search if needed
        if isSearchFocused {
            unfocusSearch()
        }
        endSelectionRun()
        selectedIndex = max(0, selectedIndex - 1)
        updateSelectedItem()
    }

    private func navigateDown() {
        // Always navigate, unfocus search if needed
        if isSearchFocused {
            unfocusSearch()
        }
        endSelectionRun()
        selectedIndex = min(filteredItems.count - 1, selectedIndex + 1)
        updateSelectedItem()
    }

    /// Ends a run of ⌘/⇧ arrows without touching what is selected.
    ///
    /// A plain arrow, or a ⌘-click, means the next extend should grow from where the cursor is now
    /// rather than from wherever the last run started. What is already selected survives, and
    /// becomes the base the next run builds on, so a user can pick a block, step past a row they do
    /// not want, and pick another block.
    private func endSelectionRun() {
        selectionAnchor = nil
    }

    /// ⌘ or ⇧ on an arrow key grows the multi-selection instead of moving the cursor alone.
    private func extendSelection(by delta: Int) {
        if isSearchFocused {
            unfocusSearch()
        }

        guard let result = ClipboardSelectionExtension.extending(
            from: selectedIndex,
            by: delta,
            in: filteredItems,
            selectedIds: selectedItemIds,
            anchor: selectionAnchor
        ) else { return }

        selectionAnchor = result.anchor
        selectedItemIds = result.selectedIds
        selectedIndex = result.index
        updateSelectedItem()
    }

    private func updateSelectedItem() {
        saveCurrentNote()
        revealedSensitiveIds.removeAll()

        guard !filteredItems.isEmpty else {
            selectedItem = nil
            editingNote = ""
            return
        }

        selectedIndex = max(0, min(selectedIndex, filteredItems.count - 1))

        if selectedIndex < filteredItems.count {
            selectedItem = filteredItems[selectedIndex]
            editingNote = selectedItem?.note ?? ""
        } else {
            selectedItem = nil
            editingNote = ""
        }
    }

    private func saveCurrentNote() {
        guard let item = selectedItem else { return }
        let trimmedNote = editingNote.trimmingCharacters(in: .whitespacesAndNewlines)
        let noteToSave = trimmedNote.isEmpty ? nil : trimmedNote

        // Only save if note actually changed
        if noteToSave != item.note {
            clipboardMonitor.updateNote(item, note: noteToSave)
        }
    }

    /// Load a lazy-loaded image from disk
    private func loadLazyImage(_ item: ClipboardItem) {
        guard item.needsImageLoad,
              !loadingImageIds.contains(item.id),
              loadedImages[item.id] == nil else { return }

        loadingImageIds.insert(item.id)

        clipboardMonitor.loadImageIfNeeded(item) { image in
            loadingImageIds.remove(item.id)
            if let image = image {
                // Only the preview reads it, and the history may unload the image while it is selected.
                loadedImages = [item.id: image]
            }
        }
    }

    private func initializeTimeCache() {
        timeAgoCache.removeAll()
        cacheTimeAgoForNewItems()
    }

    private func timeAgoText(for item: ClipboardItem) -> String {
        if let cached = timeAgoCache[item.id] { return cached }

        // Only reached if an item got into the list before the cache heard about it. Formatting one
        // row costs less than showing "unknown", which is what this fallback used to do.
        return ClipboardTimeAgo.string(
            for: item.timestamp,
            relativeTo: Date(),
            formatter: ClipboardTimeAgo.makeFormatter()
        )
    }

    /// Formats the relative time of any item that does not have one yet.
    ///
    /// The cache used to be filled once, when the popover appeared, so anything that arrived while
    /// it was open rendered as "unknown": a copy made from another app, and every edit saved as a
    /// new item, since that is created while the user is looking at the list.
    private func cacheTimeAgoForNewItems() {
        let missing = clipboardMonitor.clipboardHistory.filter { timeAgoCache[$0.id] == nil }
        guard !missing.isEmpty else { return }

        let formatter = ClipboardTimeAgo.makeFormatter()
        let now = Date()
        for item in missing {
            timeAgoCache[item.id] = ClipboardTimeAgo.string(for: item.timestamp, relativeTo: now, formatter: formatter)
        }
    }
    
    private func updatePopoverSize() {
        DispatchQueue.main.async {
            self.host.updatePopoverSize(to: NSSize(width: 520, height: self.dynamicHeight))
        }
    }
    
    private func pasteSelectedItem(asPlainText: Bool = false) {
        guard let item = selectedItem else { return }
        pasteItem(item, asPlainText: asPlainText)
    }

    private func pasteItem(_ item: ClipboardItem, asPlainText: Bool = false) {
        // After a false the pasteboard does not hold this item, so ⌘V would paste something else.
        guard clipboardMonitor.copyToClipboard(item, asPlainText: asPlainText) else {
            showActionStatus(.nothingToPaste)
            return
        }

        // Hide popover & activate previous app
        host.hidePopoverAndActivatePreviousApp()
        // Ask controller to schedule paste once previous app regains focus
        host.schedulePasteAfterActivation()
    }
    
    // MARK: - Key Event Handling
    
    private func handleKeyEvent(_ keyEvent: NSEvent) -> Bool {
        // The editor owns the keyboard while it is open. Everything below assumes a list to
        // navigate: ⌘⌫ would offer to clear the history instead of deleting to the start of a
        // line, a digit would jump the selection, ⌘V would toggle a reveal instead of pasting into
        // the text. Only the keys that leave the editor are claimed.
        if isEditing {
            return handleEditorKeyEvent(keyEvent)
        }

        // Typing belongs to the search field, and it is claimed here rather than in the switch's
        // `default` arm. Every shortcut below carries ⌘, so a bare letter can never be one, but a
        // case that matches on key code alone and then fails its inner test returns false and the
        // key reaches nobody: that is why f, d, z, e, h, v and n used to start no search at all.
        if let claimed = claimTypingForSearch(keyEvent) {
            return claimed
        }

        switch keyEvent.keyCode {
        case 126: // Up arrow
            // ⌥↑ jumps to the top. It used to be ⌘↑, and moved when ⌘ became a modifier that grows
            // the selection: ⌘↑ has to mean the same thing as ⌘↓ or neither is learnable.
            if keyEvent.modifierFlags.contains(.option) {
                endSelectionRun()
                selectedIndex = 0
                updateSelectedItem()
                return true
            }
            if extendsSelection(keyEvent) {
                extendSelection(by: -1)
                return true
            }
            navigateUp()
            return true
        case 125: // Down arrow
            if extendsSelection(keyEvent) {
                extendSelection(by: 1)
                return true
            }
            navigateDown()
            return true
        case 123: // Left arrow
            if !isSearchFocused {
                let allCases = FilterTab.allCases
                if let currentIndex = allCases.firstIndex(of: selectedFilter), currentIndex > 0 {
                    selectedFilter = allCases[currentIndex - 1]
                }
                return true
            }
        case 124: // Right arrow
            if !isSearchFocused {
                let allCases = FilterTab.allCases
                if let currentIndex = allCases.firstIndex(of: selectedFilter), currentIndex < allCases.count - 1 {
                    selectedFilter = allCases[currentIndex + 1]
                }
                return true
            }
        case 36: // Return/Enter
            // Always paste the selected item, unfocus search if needed
            if isSearchFocused {
                unfocusSearch()
            }
            // ⇧⏎ pastes the same item without the formatting it was copied with. Deliberately next
            // to the paste key rather than somewhere mnemonic: it is the same action with one thing
            // taken away. Harmless on an item that carries no formatting, which is why it is not
            // conditional on one; ⌘⇧V, the usual "paste and match style", is the app's default
            // global hotkey and cannot be taken for this.
            let asPlainText = keyEvent.modifierFlags.contains(.shift) && userPreferences.shortcutsEnabled
            pasteSelectedItem(asPlainText: asPlainText)
            return true
        case 44: // / key (slash)
            if keyEvent.modifierFlags.contains(.command) {
                showShortcuts.toggle()
                return true
            }
        case 53: // Escape
            if showShortcuts {
                showShortcuts = false
                return true
            }
            if isNoteFocused {
                if let item = selectedItem { saveNote(for: item) }
                isNoteFocused = false
                return true
            }
            if isSearchFocused {
                unfocusSearch()
                return true
            }
            host.hidePopoverAndActivatePreviousApp()
            return true
        case 3: // F key
            if keyEvent.modifierFlags.contains(.command) && userPreferences.shortcutsEnabled {
                selectedFilter = selectedFilter == .favorites ? .all : .favorites
                return true
            }
        case 2: // D key
            if keyEvent.modifierFlags.contains(.command) && userPreferences.shortcutsEnabled {
                if let item = selectedItem {
                    clipboardMonitor.toggleFavorite(item)
                    return true
                }
            }
        case 6: // Z key
            if keyEvent.modifierFlags.contains(.command) && userPreferences.shortcutsEnabled {
                if let item = selectedItem, item.type == .image {
                    showImageModal = true
                    return true
                }
            }
        case 14: // E key
            if keyEvent.modifierFlags.contains(.command) && userPreferences.shortcutsEnabled {
                if canEditSelectedItem {
                    beginEditing(caretOffset: nil)
                    return true
                }
            }
        case 4: // H key
            if keyEvent.modifierFlags.contains(.command) && userPreferences.shortcutsEnabled {
                if var item = selectedItem {
                    clipboardMonitor.toggleSensitive(item)
                    item.isSensitive.toggle()
                    if item.isAutoSensitive || item.isPasswordLike {
                        item.isManuallyUnsensitive = !item.isSensitive
                    }
                    selectedItem = item
                    return true
                }
            }
        case 9: // V key
            if keyEvent.modifierFlags.contains(.command) && userPreferences.shortcutsEnabled {
                if let item = selectedItem, item.isSensitive {
                    if revealedSensitiveIds.contains(item.id) {
                        revealedSensitiveIds.remove(item.id)
                    } else {
                        revealedSensitiveIds.insert(item.id)
                    }
                    return true
                }
            }
        case 15 where keyEvent.modifierFlags.contains(.command): // R key
            // The modifier is matched in the pattern rather than tested inside the case, for the
            // reason spelled out under `case 46`: a case that matches and then does nothing swallows
            // the key, and a bare r has to reach the search field.
            guard userPreferences.shortcutsEnabled else { return false }
            return recognizeSelectedItemText()
        case 46 where keyEvent.modifierFlags.contains(.command): // M key
            // The modifier is matched in the pattern rather than tested inside the case, unlike the
            // letters above. A case that matches and then does nothing swallows the key: that is why
            // typing f, d, z, e, h, v or n over the list starts no search, and m should not join
            // them. Only ⌘M and ⌘⇧M are claimed here, so a bare m still reaches `default` and the
            // search field, and either with shortcuts switched off does nothing rather than typing
            // an m.
            //
            // ⇧ picks the mirror action: ⌘M joins a selection into one clip, ⌘⇧M cuts one clip into
            // several. They share a key because they are the same idea in opposite directions, and
            // the two can never both apply, `splitPlan` standing down for a multi-selection.
            guard userPreferences.shortcutsEnabled else { return false }
            if keyEvent.modifierFlags.contains(.shift) {
                return splitSelectedItem()
            }
            return copyMergedSelection()
        case 45: // N key
            if keyEvent.modifierFlags.contains(.command) && userPreferences.shortcutsEnabled {
                if isNoteFocused {
                    if let item = selectedItem { saveNote(for: item) }
                    isNoteFocused = false
                } else {
                    unfocusSearch()
                    isNoteFocused = true
                }
                return true
            }
        case 51: // Backspace/Delete key
            if keyEvent.modifierFlags.contains(.command) && userPreferences.shortcutsEnabled {
                showClearConfirmation = true
                return true
            }
        case 48: // Tab
            if isSearchFocused {
                unfocusSearch()
            } else {
                isSearchFocused = true
            }
            return true
        default:
            return false
        }
        return false
    }

    /// Hands the keyboard back to the list. Both flags move together and immediately: the field
    /// gives up first responder a pass or two later, and a key typed in between belongs to a new
    /// search rather than to a field that is on its way out.
    private func unfocusSearch() {
        isSearchFocused = false
        searchFieldHasKeyboard = false
    }

    /// Typing that belongs to the search field, applied. `ClipboardSearchTyping` holds the rule and
    /// the reasoning; nil means the key was not typing and the shortcut table should have it.
    private func claimTypingForSearch(_ keyEvent: NSEvent) -> Bool? {
        let outcome = ClipboardSearchTyping.outcome(
            characters: keyEvent.characters,
            keyCode: keyEvent.keyCode,
            modifiers: keyEvent.modifierFlags,
            state: ClipboardSearchTyping.State(
                fieldHasKeyboard: searchFieldHasKeyboard,
                noteHasKeyboard: isNoteFocused,
                searchIsFocused: isSearchFocused,
                searchIsEmpty: searchText.isEmpty
            )
        )

        switch outcome {
        case .shortcut:
            return nil
        case .start(let characters):
            searchText = characters
            isSearchFocused = true
        case .extend(let characters):
            searchText += characters
        case .deleteLast:
            searchText.removeLast()
        }
        return true
    }

    /// Whether an arrow key should grow the selection rather than move the cursor.
    ///
    /// Not gated on `shortcutsEnabled`, for the same reason the bare arrows are not: this is
    /// navigating the list, which is the one thing the popover cannot be asked to stop doing.
    private func extendsSelection(_ keyEvent: NSEvent) -> Bool {
        keyEvent.modifierFlags.contains(.command) || keyEvent.modifierFlags.contains(.shift)
    }

    /// Keys handled while the editor is open. Everything not claimed here falls through to the
    /// text view, so ⌘A, ⌘C, ⌘V, ⌘X and ⌘Z all do what they do in any other text field.
    private func handleEditorKeyEvent(_ keyEvent: NSEvent) -> Bool {
        let hasCommand = keyEvent.modifierFlags.contains(.command)

        switch keyEvent.keyCode {
        case 53: // Escape
            requestCancelEdit()
            return true
        case 1 where hasCommand: // S key
            if canSaveEdit { saveEdit(thenPaste: false) }
            return true
        case 36 where hasCommand: // Return/Enter
            // Enter on its own belongs to the text view: it adds a line. Only ⌘⏎ saves and pastes,
            // which is what Enter means everywhere else in the popover.
            if canSaveEdit { saveEdit(thenPaste: true) }
            return true
        default:
            return false
        }
    }
}

private struct ProjectTitleLink: View {
    @State private var hovering = false
    var body: some View {
        Button(action: {
            if let url = URL(string: "https://github.com/rakodev/mac-clipboard") {
                NSWorkspace.shared.open(url)
            }
        }) {
            HStack(spacing: 4) {
                Text("MacClipboard")
                    .font(.system(.headline, design: .rounded))
                    .foregroundColor(.primary)
                Image(systemName: "arrow.up.right.square")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            .padding(.vertical, 2)
            .padding(.horizontal, 4)
            .background(hovering ? Color.accentColor.opacity(0.1) : Color.clear)
            .cornerRadius(4)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("Open project page on GitHub")
    }
}

/// A header action: a glyph on a 24 pt round target that lights up under the pointer.
struct HeaderIconButton: View {
    let systemName: String
    var isActive = false
    let label: LocalizedStringKey
    let help: LocalizedStringKey
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(isActive ? Color.accentColor : Color.secondary)
                .frame(width: 24, height: 24)
                .background(Circle().fill(Color.primary.opacity(isHovered ? 0.08 : 0)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .animation(.easeOut(duration: 0.12), value: isHovered)
        .accessibilityLabel(label)
        .help(help)
    }
}

/// A filter tab and how many clips it holds; the selected one sits on a highlight that slides.
private struct FilterPill: View {
    let tab: FilterTab
    let count: Int
    let isSelected: Bool
    let highlight: Namespace.ID
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Text(tab.titleKey)
                Text(verbatim: "\(count)")
                    .monospacedDigit()
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
            }
            .font(.system(.callout, design: .rounded).weight(.medium))
            .foregroundStyle(isSelected ? Color.accentColor : Color.primary)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background {
                if isSelected {
                    Capsule()
                        .fill(Color.accentColor.opacity(0.15))
                        .matchedGeometryEffect(id: "selectedFilter", in: highlight)
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(tab.titleKey))
        .accessibilityValue(Text(verbatim: "\(count)"))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

#if DEBUG
#Preview {
    let fixture = PreviewFixtures.make()
    return ContentView(clipboardMonitor: fixture.monitor, host: PreviewPopoverHost(), userPreferences: fixture.preferences)
}
#endif
