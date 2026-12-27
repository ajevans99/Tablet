#if !os(macOS)
import GameController
import SQLiteCore
import SwiftUI
import UIKit

/// The table grid on iPhone, iPad and Apple Vision Pro: a `UICollectionView` with a spreadsheet
/// layout, virtualized by cell reuse and backed by the same paged ``GridModel`` as the Mac's.
struct DataGrid: UIViewRepresentable {
    var model: GridModel
    var actions: GridActions
    @AppStorage(GridAppearance.densityKey) private var density = GridDensity.regular
    @AppStorage(GridAppearance.alternatesRowsKey) private var alternatesRows = false
    @Environment(\.gridBottomMargin) private var bottomMargin

    private var appearance: GridAppearance {
        GridAppearance(density: density, alternatesRows: alternatesRows)
    }

    func makeUIView(context: Context) -> GridView {
        let view = GridView()
        view.actions = actions
        view.apply(appearance)
        view.setModel(model)
        return view
    }

    func updateUIView(_ view: GridView, context: Context) {
        view.actions = actions
        view.bottomMargin = bottomMargin
        view.apply(appearance)
        view.setModel(model)
    }

    static func dismantleUIView(_ view: GridView, coordinator: ()) {
        view.detach()
    }
}

extension EnvironmentValues {
    /// Room to leave after a grid's last row, for what covers the bottom of the grid.
    @Entry var gridBottomMargin: CGFloat = 0
}

final class GridView: UIView, UICollectionViewDataSource, UICollectionViewDelegate, UIGestureRecognizerDelegate, GridModelView {
    private let layout = GridLayout()
    private let collectionView: UICollectionView
    var actions = GridActions()
    var bottomMargin: CGFloat = 0 {
        didSet { if bottomMargin != oldValue { collectionView.contentInset.bottom = bottomMargin } }
    }
    private(set) var model: GridModel?
    private var appearance: GridAppearance?
    private var didAutosize = false
    /// A sort or filter changed after autosizing: widen the columns to the new first page.
    private var refitsColumnsOnFirstPage = false
    /// Columns whose width the user set, here or in an earlier session; autosizing leaves them.
    private var userSizedColumns = Set<Int>()
    /// Widths dragged since the last save, by column name.
    private var unsavedWidths: [String: CGFloat] = [:]
    private var widthSaveTask: Task<Void, Never>?
    /// Where a Shift-click or Shift-arrow selection extends from.
    private var selectionAnchor: Int?
    /// The cell under the pointer, which shows its foreign key's arrow.
    private var hoveredCell: (row: Int, column: Int)?
    private var resizing: (column: Int, startWidth: CGFloat)?

    override init(frame: CGRect) {
        collectionView = UICollectionView(frame: .zero, collectionViewLayout: layout)
        super.init(frame: frame)
        collectionView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(collectionView)
        NSLayoutConstraint.activate([
            collectionView.leadingAnchor.constraint(equalTo: leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: trailingAnchor),
            collectionView.topAnchor.constraint(equalTo: topAnchor),
            collectionView.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.isPrefetchingEnabled = false
        collectionView.allowsSelection = false
        collectionView.backgroundColor = GridColors.background
        collectionView.alwaysBounceVertical = true
        #if !os(visionOS)
        collectionView.keyboardDismissMode = .onDrag
        #endif
        collectionView.accessibilityLabel = String(localized: "Rows")
        collectionView.register(GridCell.self, forCellWithReuseIdentifier: GridCell.reuseIdentifier)
        collectionView.register(
            GridHeaderView.self, forSupplementaryViewOfKind: GridLayout.headerKind, withReuseIdentifier: GridHeaderView.reuseIdentifier)
        collectionView.register(
            GridRowNumberView.self, forSupplementaryViewOfKind: GridLayout.rowNumberKind,
            withReuseIdentifier: GridRowNumberView.reuseIdentifier)
        collectionView.register(
            GridCornerView.self, forSupplementaryViewOfKind: GridLayout.cornerKind, withReuseIdentifier: GridCornerView.reuseIdentifier)
        layout.headerHeight = GridMetrics.headerHeight

        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped(_:)))
        tap.delegate = self
        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(doubleTapped(_:)))
        doubleTap.numberOfTapsRequired = 2
        doubleTap.delegate = self
        let resize = UIPanGestureRecognizer(target: self, action: #selector(resized(_:)))
        resize.delegate = self
        collectionView.panGestureRecognizer.require(toFail: resize)
        collectionView.addGestureRecognizer(tap)
        collectionView.addGestureRecognizer(doubleTap)
        collectionView.addGestureRecognizer(resize)
        collectionView.addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(hovered(_:))))
        collectionView.addInteraction(UIPointerInteraction(delegate: self))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        autosizeColumns()
    }

    func detach() {
        saveColumnWidths()
        model?.view = nil
    }

    func setModel(_ newModel: GridModel) {
        guard newModel !== model else { return }
        saveColumnWidths()
        model?.view = nil
        model = newModel
        newModel.view = self
        didAutosize = false
        refitsColumnsOnFirstPage = false
        selectionAnchor = nil
        hoveredCell = nil
        rebuildColumns()
        autosizeColumns()
        layout.rowCount = newModel.displayRowCount
        collectionView.reloadData()
        scrollToTop()
        visibleRowsChanged()
        if newModel.isPageLoaded(containing: 0) { selectPending() }
    }

    // MARK: Appearance

    func apply(_ newAppearance: GridAppearance) {
        guard newAppearance != appearance else { return }
        let topRow = layout.rows(in: visibleContentRect).lowerBound
        appearance = newAppearance
        layout.rowHeight = newAppearance.density.rowHeight
        collectionView.layoutIfNeeded()
        refreshVisibleCells()
        if topRow > 0 { scrollToRow(topRow, column: nil, alignTop: true) }
    }

    // MARK: Columns

    private func rebuildColumns() {
        guard let model else { return }
        let saved = ColumnWidthStore.shared.widths(database: model.databaseURL, table: model.description.ref)
        userSizedColumns = []
        let widths = model.columns.enumerated().map { index, column in
            if let width = saved[column.name] {
                userSizedColumns.insert(index)
                return clamp(width)
            }
            return ColumnHeader.initialWidth(for: column)
        }
        layout.setColumnWidths(widths)
        layout.gutterWidth = rowNumberWidth(for: model.displayRowCount)
    }

    private func clamp(_ width: CGFloat) -> CGFloat {
        min(max(width, 40 * GridFonts.scale), 1_000)
    }

    private static let digitWidth = TextLine("0", font: GridFonts.rowNumber).width

    private func rowNumberWidth(for count: Int) -> CGFloat {
        let digits = max(3, String(max(count, 1)).count + 1)
        return (CGFloat(digits) * Self.digitWidth + 18).rounded(.up)
    }

    /// `ColumnHeader.contentWidth` allows for the Mac's cell padding; cells here are inset
    /// further on each side.
    private static let extraPadding = max(0, GridMetrics.inset * 2 + 2 - 16)

    /// Sizes columns to their header and first page of content, once per table.
    private func autosizeColumns() {
        // Columns are capped against the window's width, which is unknown until then.
        guard !didAutosize, window != nil, let model, model.isPageLoaded(containing: 0) else { return }
        didAutosize = true
        fitColumns(growOnly: false)
    }

    /// Fits the columns autosizing manages to their header and the rows at the top. With
    /// `growOnly`, columns only widen, so a re-sort doesn't make the grid jump narrower.
    private func fitColumns(growOnly: Bool) {
        guard let model else { return }
        let sampleRows = min(model.displayRowCount, 60)
        // A column never starts wider than most of the screen, so the next one shows too. The
        // window's width stands in for the grid's, which is tiny while a document zooms open.
        let widest = min(320 * GridFonts.scale, max((window?.bounds.width ?? bounds.width) * 0.5, 160))
        var widths = layout.columnWidths
        for (index, column) in model.columns.enumerated() where !userSizedColumns.contains(index) {
            var width = ColumnHeader.title(for: column).size().width + GridMetrics.inset * 2 + 16
            for row in 0..<sampleRows {
                guard case .loaded(let content) = model.cell(row: row, column: index) else { continue }
                width = max(width, ColumnHeader.contentWidth(content) + Self.extraPadding)
                if width >= widest { break }
            }
            let fitted = min(max(width, 56 * GridFonts.scale), widest).rounded(.up)
            if !growOnly || fitted > widths[index] { widths[index] = fitted }
        }
        if widths != layout.columnWidths { layout.setColumnWidths(widths) }
    }

    private func setWidth(_ width: CGFloat, ofColumn column: Int) {
        guard let model else { return }
        var widths = layout.columnWidths
        widths[column] = clamp(width)
        layout.setColumnWidths(widths)
        userSizedColumns.insert(column)
        unsavedWidths[model.columns[column].name] = widths[column]
        widthSaveTask?.cancel()
        widthSaveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            self?.saveColumnWidths()
        }
    }

    private func saveColumnWidths() {
        widthSaveTask?.cancel()
        widthSaveTask = nil
        guard let model, !unsavedWidths.isEmpty else { return }
        ColumnWidthStore.shared.save(unsavedWidths, database: model.databaseURL, table: model.description.ref)
        unsavedWidths = [:]
    }

    // MARK: Data source

    func numberOfSections(in collectionView: UICollectionView) -> Int { 1 }

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        layout.rowCount * layout.columnCount
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(withReuseIdentifier: GridCell.reuseIdentifier, for: indexPath)
        guard let cell = cell as? GridCell, let model else { return cell }
        let (row, column) = layout.cell(forItem: indexPath.item)
        configure(cell, row: row, column: column, model: model)
        cell.activate = { [weak self] in self?.select(row: row, column: column, extend: false, toggle: false) }
        cell.followLink = { [weak self] in self?.followForeignKey(row: row, column: column, key: nil) }
        cell.showInInspector = { [weak self] in
            self?.select(row: row, column: column, extend: false, toggle: false)
            self?.actions.showInspector?()
        }
        return cell
    }

    private func configure(_ cell: GridCell, row: Int, column: Int, model: GridModel) {
        let gridColumn = model.columns[column]
        let state = model.cell(row: row, column: column)
        cell.configure(
            state, trailing: gridColumn.prefersTrailingAlignment,
            linkTarget: actions.followForeignKey == nil ? nil : gridColumn.foreignKeyTarget,
            title: String(localized: "\(gridColumn.title), row \(row + 1)"))
        cell.style = style(row: row, column: column, model: model)
        if case .loaded = state { model.noteRowsDisplayed() }
    }

    private func style(row: Int, column: Int, model: GridModel) -> GridCell.Style {
        let isFocused = model.focus.map { $0.row == row && $0.column == column } ?? false
        let isHovered = hoveredCell.map { $0.row == row && $0.column == column } ?? false
        return GridCell.Style(
            isRowSelected: model.selectedRows.contains(row),
            isFocused: isFocused,
            isStriped: appearance?.alternatesRows == true && !row.isMultiple(of: 2),
            drawsRowLine: appearance?.alternatesRows != true,
            showsLinkArrow: isFocused || isHovered
        )
    }

    func collectionView(
        _ collectionView: UICollectionView, viewForSupplementaryElementOfKind kind: String, at indexPath: IndexPath
    ) -> UICollectionReusableView {
        switch kind {
        case GridLayout.headerKind:
            let view = collectionView.dequeueReusableSupplementaryView(
                ofKind: kind, withReuseIdentifier: GridHeaderView.reuseIdentifier, for: indexPath)
            if let view = view as? GridHeaderView { configure(view, column: indexPath.item) }
            return view
        case GridLayout.rowNumberKind:
            let view = collectionView.dequeueReusableSupplementaryView(
                ofKind: kind, withReuseIdentifier: GridRowNumberView.reuseIdentifier, for: indexPath)
            if let view = view as? GridRowNumberView, let model {
                view.configure(row: indexPath.item, approximate: model.isRowApproximate(indexPath.item))
                view.isRowSelected = model.selectedRows.contains(indexPath.item)
            }
            return view
        default:
            let view = collectionView.dequeueReusableSupplementaryView(
                ofKind: kind, withReuseIdentifier: GridCornerView.reuseIdentifier, for: indexPath)
            (view as? GridCornerView)?.clearSort = { [weak self] in self?.model?.setSort(nil) }
            return view
        }
    }

    private func configure(_ view: GridHeaderView, column: Int) {
        guard let model, model.columns.indices.contains(column) else { return }
        let gridColumn = model.columns[column]
        let sort = model.sort?.column == gridColumn.name ? model.sort : nil
        view.configure(
            column: column, title: ColumnHeader.title(for: gridColumn), name: gridColumn.title, ascending: sort?.ascending,
            hint: ColumnHeader.toolTip(for: gridColumn, sortIsCheap: model.isSortCheap(gridColumn.name)))
        view.menuProvider = { [weak self] column in self?.headerMenu(column: column) }
    }

    // MARK: Gestures

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
    ) -> Bool {
        gestureRecognizer is UITapGestureRecognizer && other is UITapGestureRecognizer
    }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let pan = gestureRecognizer as? UIPanGestureRecognizer, pan.view === collectionView,
            pan !== collectionView.panGestureRecognizer
        else { return super.gestureRecognizerShouldBegin(gestureRecognizer) }
        // Only a mostly sideways drag that starts on a column's edge resizes it.
        let velocity = pan.velocity(in: collectionView)
        guard abs(velocity.x) > abs(velocity.y),
            case .headerEdge = layout.region(at: pan.location(in: collectionView))
        else { return false }
        return true
    }

    @objc private func tapped(_ recognizer: UITapGestureRecognizer) {
        guard recognizer.state == .ended, let model else { return }
        // Focus is only for a hardware keyboard's arrows and shortcuts. Without one, UIKit can
        // decide the focused grid needs the onscreen keyboard, and shows it when a menu opens.
        if GCKeyboard.coalesced != nil { becomeFirstResponder() }
        let point = recognizer.location(in: collectionView)
        let modifiers = recognizer.modifierFlags
        switch layout.region(at: point) {
        case .corner:
            model.setSort(nil)
        case .header(let column), .headerEdge(let column):
            toggleSort(column: column)
        case .rowNumber(let row):
            select(row: row, column: nil, extend: modifiers.contains(.shift), toggle: modifiers.contains(.command))
        case .cell(let row, let column):
            if tapIsOnLinkArrow(point, row: row, column: column) || (modifiers.contains(.command) && isLink(row: row, column: column)) {
                followForeignKey(row: row, column: column, key: nil)
            } else {
                select(row: row, column: column, extend: modifiers.contains(.shift), toggle: modifiers.contains(.command))
            }
        case .none:
            break
        }
    }

    @objc private func doubleTapped(_ recognizer: UITapGestureRecognizer) {
        guard recognizer.state == .ended else { return }
        switch layout.region(at: recognizer.location(in: collectionView)) {
        case .cell, .rowNumber: actions.showInspector?()
        default: break
        }
    }

    @objc private func resized(_ recognizer: UIPanGestureRecognizer) {
        switch recognizer.state {
        case .began:
            if case .headerEdge(let column) = layout.region(at: recognizer.location(in: collectionView)) {
                resizing = (column, layout.columnWidths[column])
            }
        case .changed:
            guard let resizing else { return }
            setWidth(resizing.startWidth + recognizer.translation(in: collectionView).x, ofColumn: resizing.column)
        default:
            resizing = nil
        }
    }

    @objc private func hovered(_ recognizer: UIHoverGestureRecognizer) {
        var cell: (row: Int, column: Int)?
        if recognizer.state == .began || recognizer.state == .changed,
            case .cell(let row, let column) = layout.region(at: recognizer.location(in: collectionView)),
            isLink(row: row, column: column)
        {
            cell = (row, column)
        }
        guard cell?.row != hoveredCell?.row || cell?.column != hoveredCell?.column else { return }
        let previous = hoveredCell
        hoveredCell = cell
        for changed in [previous, cell].compactMap(\.self) { refreshCell(row: changed.row, column: changed.column) }
    }

    private func isLink(row: Int, column: Int) -> Bool {
        guard let model, actions.followForeignKey != nil, model.columns[column].foreignKeyTarget != nil,
            let content = model.loadedCell(row: row, column: column)
        else { return false }
        return content.kind != .null
    }

    private func tapIsOnLinkArrow(_ point: CGPoint, row: Int, column: Int) -> Bool {
        let indexPath = IndexPath(item: layout.item(row: row, column: column), section: 0)
        guard let cell = collectionView.cellForItem(at: indexPath) as? GridCell, let arrow = cell.linkArrowRect else { return false }
        // A finger needs more room than the arrow itself.
        return arrow.insetBy(dx: -10, dy: -10).contains(collectionView.convert(point, to: cell))
    }

    // MARK: Sorting

    private func toggleSort(column: Int) {
        guard let model else { return }
        let name = model.columns[column].name
        let ascending = model.sort?.column == name ? !(model.sort?.ascending ?? false) : true
        Platform.play(.selection)
        model.setSort(SortSpec(column: name, ascending: ascending))
    }

    private func headerMenu(column: Int) -> UIMenu? {
        guard let model, model.columns.indices.contains(column) else { return nil }
        let gridColumn = model.columns[column]
        let sort = model.sort
        var items: [UIMenuElement] = [
            UIAction(
                title: String(localized: "Sort Ascending"), image: UIImage(systemName: "arrow.up"),
                state: sort?.column == gridColumn.name && sort?.ascending == true ? .on : .off
            ) { [weak model] _ in model?.setSort(SortSpec(column: gridColumn.name, ascending: true)) },
            UIAction(
                title: String(localized: "Sort Descending"), image: UIImage(systemName: "arrow.down"),
                state: sort?.column == gridColumn.name && sort?.ascending == false ? .on : .off
            ) { [weak model] _ in model?.setSort(SortSpec(column: gridColumn.name, ascending: false)) },
        ]
        if sort != nil {
            items.append(UIAction(title: String(localized: "Clear Sort")) { [weak model] _ in model?.setSort(nil) })
        }
        let copy = UIAction(title: String(localized: "Copy Column Name"), image: UIImage(systemName: "doc.on.doc")) { _ in
            Platform.copy(gridColumn.name)
        }
        let subtitle = model.isSortCheap(gridColumn.name) ? nil : String(localized: "Not indexed: sorting reads the whole table")
        return UIMenu(
            title: gridColumn.title, subtitle: subtitle,
            children: [UIMenu(options: .displayInline, children: items), copy])
    }

    // MARK: Selection

    private func select(row: Int, column: Int?, extend: Bool, toggle: Bool) {
        guard let model, row < layout.rowCount else { return }
        var rows = model.selectedRows
        if extend, let anchor = selectionAnchor {
            rows = IndexSet(integersIn: min(anchor, row)...max(anchor, row))
        } else if toggle {
            if rows.contains(row) { rows.remove(row) } else { rows.insert(row) }
            selectionAnchor = row
        } else {
            rows = [row]
            selectionAnchor = row
        }
        let focusRow = rows.contains(row) ? row : rows.first
        model.select(rows: rows, focusRow: focusRow, column: column)
        refreshVisibleCells()
    }

    private func followForeignKey(row: Int, column: Int, key: Int?) {
        guard let model, let followForeignKey = actions.followForeignKey, model.columns[column].foreignKeyTarget != nil else {
            return
        }
        model.select(rows: [row], focusRow: row, column: column)
        selectionAnchor = row
        refreshVisibleCells()
        followForeignKey(row, column, key)
    }

    /// Selects a row the session asked for (a foreign-key target, or the row Back returns to).
    private func selectPending() {
        guard let model, let pending = model.takePendingSelection(), pending.row < layout.rowCount else { return }
        model.select(rows: [pending.row], focusRow: pending.row, column: pending.column)
        selectionAnchor = pending.row
        refreshVisibleCells()
        scrollToRow(pending.row, column: pending.column, alignTop: false)
        if pending.flashes { flashRow(pending.row) }
    }

    /// Lights `row` and lets it fade, to show where a jump landed, such as the row a foreign key
    /// refers to.
    private func flashRow(_ row: Int) {
        guard row < layout.rowCount else { return }
        let visible = visibleContentRect
        let frame = layout.frame(row: row, column: 0)
        let flash = UIView(frame: CGRect(x: visible.minX, y: frame.minY, width: visible.width, height: frame.height))
        flash.backgroundColor = tintColor.withAlphaComponent(0.3)
        flash.isUserInteractionEnabled = false
        flash.alpha = 0
        // Over the cells, under the pinned header and row numbers.
        flash.layer.zPosition = 5
        collectionView.addSubview(flash)
        UIView.animate(withDuration: 0.12, delay: 0, options: [.curveEaseOut]) {
            flash.alpha = 1
        } completion: { _ in
            UIView.animate(withDuration: 0.7, delay: 0.2, options: [.curveEaseIn]) {
                flash.alpha = 0
            } completion: { _ in
                flash.removeFromSuperview()
            }
        }
    }

    /// Moves the focus with the arrow keys; Shift extends the selection up or down.
    private func moveFocus(rows: Int, columns: Int, extend: Bool) {
        guard let model, layout.rowCount > 0, layout.columnCount > 0 else { return }
        let focus = model.focus.map { (row: $0.row, column: $0.column) } ?? (row: 0, column: 0)
        let row = min(max(focus.row + rows, 0), layout.rowCount - 1)
        let column = min(max(focus.column + columns, 0), layout.columnCount - 1)
        if columns != 0, rows == 0 {
            model.select(rows: model.selectedRows, focusRow: row, column: column)
            refreshVisibleCells()
        } else {
            if !extend { selectionAnchor = nil }
            if extend, selectionAnchor == nil { selectionAnchor = focus.row }
            select(row: row, column: column, extend: extend, toggle: false)
        }
        scrollToRow(row, column: column, alignTop: false)
    }

    // MARK: Scrolling

    /// The content the user can see: the bounds less the bars and the pinned header and numbers.
    private var visibleContentRect: CGRect {
        let inset = collectionView.adjustedContentInset
        var rect = collectionView.bounds.inset(by: inset)
        rect.origin.y += layout.headerHeight
        rect.size.height -= layout.headerHeight
        rect.origin.x += layout.gutterWidth
        rect.size.width -= layout.gutterWidth
        return rect
    }

    private func scrollToTop() {
        let inset = collectionView.adjustedContentInset
        collectionView.setContentOffset(CGPoint(x: -inset.left, y: -inset.top), animated: false)
    }

    /// Scrolls just far enough to show `row` (and `column`), or puts `row` at the top.
    private func scrollToRow(_ row: Int, column: Int?, alignTop: Bool) {
        guard row < layout.rowCount else { return }
        collectionView.layoutIfNeeded()
        let visible = visibleContentRect
        let target = layout.frame(row: row, column: column ?? 0)
        var offset = collectionView.contentOffset
        if alignTop || target.minY < visible.minY {
            offset.y += target.minY - visible.minY
        } else if target.maxY > visible.maxY {
            offset.y += target.maxY - visible.maxY
        }
        if column != nil {
            if target.minX < visible.minX {
                offset.x += target.minX - visible.minX
            } else if target.maxX > visible.maxX {
                offset.x += min(target.maxX - visible.maxX, target.minX - visible.minX)
            }
        }
        let inset = collectionView.adjustedContentInset
        let size = collectionView.contentSize
        let bounds = collectionView.bounds.size
        offset.x = min(max(offset.x, -inset.left), max(size.width - bounds.width + inset.right, -inset.left))
        offset.y = min(max(offset.y, -inset.top), max(size.height - bounds.height + inset.bottom, -inset.top))
        collectionView.setContentOffset(offset, animated: false)
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        visibleRowsChanged()
    }

    private func visibleRowsChanged() {
        guard let model else { return }
        let rows = layout.rows(in: visibleContentRect)
        model.prefetch(rows: rows.lowerBound..<max(rows.upperBound, rows.lowerBound + 1))
    }

    // MARK: Refreshing what's on screen

    /// Configures the cells and row numbers on screen again for the model's selection and focus.
    private func refreshVisibleCells() {
        guard let model else { return }
        for indexPath in collectionView.indexPathsForVisibleItems {
            guard let cell = collectionView.cellForItem(at: indexPath) as? GridCell else { continue }
            let (row, column) = layout.cell(forItem: indexPath.item)
            cell.style = style(row: row, column: column, model: model)
        }
        for indexPath in collectionView.indexPathsForVisibleSupplementaryElements(ofKind: GridLayout.rowNumberKind) {
            let view = collectionView.supplementaryView(forElementKind: GridLayout.rowNumberKind, at: indexPath)
            (view as? GridRowNumberView)?.isRowSelected = model.selectedRows.contains(indexPath.item)
        }
    }

    private func refreshCell(row: Int, column: Int) {
        guard let model, row < layout.rowCount, column < layout.columnCount else { return }
        let indexPath = IndexPath(item: layout.item(row: row, column: column), section: 0)
        (collectionView.cellForItem(at: indexPath) as? GridCell)?.style = style(row: row, column: column, model: model)
    }

    /// Configures the views already on screen for `rows` again, instead of reloading them.
    private func reconfigure(rows: Range<Int>) {
        guard let model, !rows.isEmpty else { return }
        for indexPath in collectionView.indexPathsForVisibleItems {
            let (row, column) = layout.cell(forItem: indexPath.item)
            guard rows.contains(row), let cell = collectionView.cellForItem(at: indexPath) as? GridCell else { continue }
            configure(cell, row: row, column: column, model: model)
        }
        for indexPath in collectionView.indexPathsForVisibleSupplementaryElements(ofKind: GridLayout.rowNumberKind)
        where rows.contains(indexPath.item) {
            let view = collectionView.supplementaryView(forElementKind: GridLayout.rowNumberKind, at: indexPath)
            (view as? GridRowNumberView)?.configure(row: indexPath.item, approximate: model.isRowApproximate(indexPath.item))
        }
    }

    private func reloadHeaders() {
        for indexPath in collectionView.indexPathsForVisibleSupplementaryElements(ofKind: GridLayout.headerKind) {
            let view = collectionView.supplementaryView(forElementKind: GridLayout.headerKind, at: indexPath)
            if let view = view as? GridHeaderView { configure(view, column: indexPath.item) }
        }
    }

    /// Takes the model's row count, keeping the scroll position.
    private func reloadAll() {
        guard let model else { return }
        layout.rowCount = model.displayRowCount
        layout.gutterWidth = rowNumberWidth(for: model.displayRowCount)
        collectionView.reloadData()
    }

    // MARK: GridModelView

    func gridModel(_ model: GridModel, didLoadRows rows: Range<Int>) {
        guard model === self.model else { return }
        if rows.lowerBound == 0, !didAutosize {
            autosizeColumns()
        } else if rows.lowerBound == 0, refitsColumnsOnFirstPage {
            refitsColumnsOnFirstPage = false
            fitColumns(growOnly: true)
        }
        reconfigure(rows: rows)
        selectPending()
    }

    func gridModel(_ model: GridModel, didChangeCellsIn rows: Range<Int>) {
        guard model === self.model else { return }
        reconfigure(rows: rows)
    }

    func gridModelDidChangeRowCount(_ model: GridModel) {
        guard model === self.model, model.displayRowCount != layout.rowCount else { return }
        reloadAll()
        visibleRowsChanged()
    }

    func gridModelDidInvalidate(_ model: GridModel) {
        guard model === self.model else { return }
        reloadAll()
        visibleRowsChanged()
    }

    func gridModelDidChangeQuery(_ model: GridModel) {
        guard model === self.model else { return }
        selectionAnchor = nil
        refitsColumnsOnFirstPage = didAutosize
        reloadAll()
        reloadHeaders()
        scrollToTop()
        visibleRowsChanged()
    }

    func gridModelDidChangeFocus(_ model: GridModel) {
        guard model === self.model else { return }
        if model.selectedRows.count == 1 { selectionAnchor = model.selectedRows.first }
        refreshVisibleCells()
        if let focus = model.focus { scrollToRow(focus.row, column: focus.column, alignTop: false) }
    }

    func gridModelDidRequestSelection(_ model: GridModel) {
        guard model === self.model, model.pendingSelection != nil, model.isPageLoaded(containing: 0) else { return }
        selectPending()
    }

    // MARK: Context menus

    func collectionView(
        _ collectionView: UICollectionView, contextMenuConfigurationForItemsAt indexPaths: [IndexPath], point: CGPoint
    ) -> UIContextMenuConfiguration? {
        guard let model, let indexPath = indexPaths.first else { return nil }
        let (row, column) = layout.cell(forItem: indexPath.item)
        // As on the Mac, a menu on a row outside the selection selects it first.
        if !model.selectedRows.contains(row) {
            select(row: row, column: column, extend: false, toggle: false)
        } else {
            model.select(rows: model.selectedRows, focusRow: row, column: column)
            refreshVisibleCells()
        }
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            self?.cellMenu(row: row, column: column)
        }
    }

    private func cellMenu(row: Int, column: Int) -> UIMenu? {
        guard let model else { return nil }
        let gridColumn = model.columns[column]
        let count = model.selectedRows.count
        let copy = actions.copy
        let copyItems = UIMenu(
            options: .displayInline,
            children: [
                UIAction(
                    title: count == 1 ? String(localized: "Copy Row") : String(localized: "Copy \(count.formatted()) Rows"),
                    image: UIImage(systemName: "doc.on.doc")
                ) { _ in copy?(.rows) },
                UIAction(title: String(localized: "Copy with Column Names")) { _ in copy?(.rowsWithColumnNames) },
                UIAction(title: String(localized: "Copy as JSON")) { _ in copy?(.json) },
                UIAction(title: String(localized: "Copy “\(gridColumn.name)” Value")) { _ in copy?(.cell) },
            ])
        var children: [UIMenuElement] = [copyItems]
        if actions.followForeignKey != nil {
            // A column can be part of several keys; each gets an item.
            let keys = model.description.foreignKeys.filter { $0.originColumns.contains(gridColumn.name) }
            children += keys.map { key in
                let title =
                    keys.count == 1
                    ? String(localized: "Open Referenced Row in \(key.destinationTable)")
                    : String(localized: "Open Referenced Row in \(key.destinationTable) (\(key.originColumns.joined(separator: ", ")))")
                return UIAction(title: title, image: UIImage(systemName: "arrow.right.circle")) { [weak self] _ in
                    self?.followForeignKey(row: row, column: column, key: key.id)
                }
            }
        }
        children.append(
            UIAction(title: String(localized: "Show in Inspector"), image: UIImage(systemName: "info.circle")) { [weak self] _ in
                self?.actions.showInspector?()
            })
        return UIMenu(children: children)
    }

    // MARK: Keyboard

    override var canBecomeFirstResponder: Bool { true }

    override var keyCommands: [UIKeyCommand]? {
        let moves: [(String, UIKeyModifierFlags, Selector)] = [
            (UIKeyCommand.inputUpArrow, [], #selector(moveUp)),
            (UIKeyCommand.inputDownArrow, [], #selector(moveDown)),
            (UIKeyCommand.inputLeftArrow, [], #selector(moveLeft)),
            (UIKeyCommand.inputRightArrow, [], #selector(moveRight)),
            (UIKeyCommand.inputUpArrow, .shift, #selector(extendUp)),
            (UIKeyCommand.inputDownArrow, .shift, #selector(extendDown)),
            ("\r", [], #selector(openInspector)),
        ]
        return moves.map { input, modifiers, action in
            let command = UIKeyCommand(input: input, modifierFlags: modifiers, action: action)
            command.wantsPriorityOverSystemBehavior = true
            return command
        }
    }

    @objc private func moveUp() { moveFocus(rows: -1, columns: 0, extend: false) }
    @objc private func moveDown() { moveFocus(rows: 1, columns: 0, extend: false) }
    @objc private func moveLeft() { moveFocus(rows: 0, columns: -1, extend: false) }
    @objc private func moveRight() { moveFocus(rows: 0, columns: 1, extend: false) }
    @objc private func extendUp() { moveFocus(rows: -1, columns: 0, extend: true) }
    @objc private func extendDown() { moveFocus(rows: 1, columns: 0, extend: true) }
    @objc private func openInspector() { actions.showInspector?() }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if action == #selector(copy(_:)) { return model?.focus != nil && actions.copy != nil }
        if action == #selector(find(_:)) { return actions.findRows != nil }
        return super.canPerformAction(action, withSender: sender)
    }

    override func copy(_ sender: Any?) {
        actions.copy?(.rows)
    }

    override func find(_ sender: Any?) {
        actions.findRows?()
    }
}

extension GridView: UIPointerInteractionDelegate {
    /// Shows the column-resize pointer over a column's edge in the header.
    func pointerInteraction(_ interaction: UIPointerInteraction, regionFor request: UIPointerRegionRequest, defaultRegion: UIPointerRegion)
        -> UIPointerRegion?
    {
        guard case .headerEdge(let column) = layout.region(at: request.location) else { return nil }
        return UIPointerRegion(rect: CGRect(x: request.location.x - 6, y: request.location.y - 6, width: 12, height: 12), identifier: column as NSNumber)
    }

    func pointerInteraction(_ interaction: UIPointerInteraction, styleFor region: UIPointerRegion) -> UIPointerStyle? {
        UIPointerStyle(shape: .verticalBeam(length: layout.headerHeight), constrainedAxes: .vertical)
    }
}
#endif
