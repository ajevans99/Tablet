#if !os(macOS)
import UIKit

/// A spreadsheet layout for ``GridView``: one item per cell, in row-major order, with the
/// column headers pinned to the top, the row numbers pinned to the leading edge, and a corner
/// where they meet.
///
/// Rows have one height and columns their own widths, so every frame is arithmetic: no
/// attributes are kept for cells off screen, and a table of millions of rows lays out as fast
/// as one of ten.
final class GridLayout: UICollectionViewLayout {
    static let headerKind = "GridHeader"
    static let rowNumberKind = "GridRowNumber"
    static let cornerKind = "GridCorner"

    var rowCount = 0 {
        didSet { if rowCount != oldValue { invalidateLayout() } }
    }
    var rowHeight: CGFloat = 34 {
        didSet { if rowHeight != oldValue { invalidateLayout() } }
    }
    var headerHeight: CGFloat = 36 {
        didSet { if headerHeight != oldValue { invalidateLayout() } }
    }
    var gutterWidth: CGFloat = 48 {
        didSet { if gutterWidth != oldValue { invalidateLayout() } }
    }
    private(set) var columnWidths: [CGFloat] = []
    /// Where each column starts, after the gutter, plus where the last one ends.
    private var columnOffsets: [CGFloat] = [0]

    var columnCount: Int { columnWidths.count }

    func setColumnWidths(_ widths: [CGFloat]) {
        columnWidths = widths
        columnOffsets = widths.reduce(into: [0]) { $0.append($0.last! + $1) }
        invalidateLayout()
    }

    // MARK: Geometry

    func item(row: Int, column: Int) -> Int { row * columnCount + column }

    func cell(forItem item: Int) -> (row: Int, column: Int) {
        guard columnCount > 0 else { return (0, 0) }
        return (item / columnCount, item % columnCount)
    }

    func frame(row: Int, column: Int) -> CGRect {
        CGRect(
            x: gutterWidth + columnOffsets[column], y: headerHeight + CGFloat(row) * rowHeight,
            width: columnWidths[column], height: rowHeight)
    }

    /// Where the pinned header and row numbers sit for the current scroll position.
    private var pinnedOrigin: CGPoint {
        guard let collectionView else { return .zero }
        let offset = collectionView.contentOffset
        let inset = collectionView.adjustedContentInset
        return CGPoint(x: max(offset.x + inset.left, 0), y: max(offset.y + inset.top, 0))
    }

    /// The rows that meet `rect`, in content coordinates.
    func rows(in rect: CGRect) -> Range<Int> {
        guard rowCount > 0, rowHeight > 0 else { return 0..<0 }
        let first = Int(floor((rect.minY - headerHeight) / rowHeight))
        let last = Int(ceil((rect.maxY - headerHeight) / rowHeight))
        let lower = min(max(first, 0), rowCount)
        return lower..<min(max(last, lower), rowCount)
    }

    /// The columns that meet `rect`, in content coordinates.
    func columns(in rect: CGRect) -> Range<Int> {
        guard columnCount > 0 else { return 0..<0 }
        let first = column(atX: rect.minX - gutterWidth)
        let last = column(atX: rect.maxX - gutterWidth)
        return first..<last + 1
    }

    /// The column under `x`, measured from the end of the gutter, clamped to the columns.
    private func column(atX x: CGFloat) -> Int {
        var low = 0
        var high = columnCount - 1
        while low < high {
            let middle = (low + high + 1) / 2
            if columnOffsets[middle] <= x { low = middle } else { high = middle - 1 }
        }
        return low
    }

    /// What's under `point` in the collection view's coordinates.
    enum Region: Equatable {
        case corner
        case header(column: Int)
        /// Close enough to the trailing edge of `column` to drag its width.
        case headerEdge(column: Int)
        case rowNumber(row: Int)
        case cell(row: Int, column: Int)
        case none
    }

    func region(at point: CGPoint, edgeSlop: CGFloat = 12) -> Region {
        let pinned = pinnedOrigin
        let inHeader = point.y < pinned.y + headerHeight
        let inGutter = point.x < pinned.x + gutterWidth
        if inHeader, inGutter { return .corner }
        let x = point.x - gutterWidth
        if inHeader {
            guard columnCount > 0, x >= 0, x < columnOffsets[columnCount] + edgeSlop else { return .none }
            let column = column(atX: x)
            if abs(columnOffsets[column + 1] - x) <= edgeSlop { return .headerEdge(column: column) }
            if column > 0, abs(x - columnOffsets[column]) <= edgeSlop { return .headerEdge(column: column - 1) }
            return .header(column: column)
        }
        let row = Int(floor((point.y - headerHeight) / rowHeight))
        guard row >= 0, row < rowCount else { return .none }
        if inGutter { return .rowNumber(row: row) }
        guard columnCount > 0, x >= 0, x < columnOffsets[columnCount] else { return .none }
        return .cell(row: row, column: column(atX: x))
    }

    // MARK: UICollectionViewLayout

    override var collectionViewContentSize: CGSize {
        CGSize(width: gutterWidth + columnOffsets[columnCount], height: headerHeight + CGFloat(rowCount) * rowHeight)
    }

    /// The header and row numbers move with every scroll.
    override func shouldInvalidateLayout(forBoundsChange newBounds: CGRect) -> Bool { true }

    override func layoutAttributesForElements(in rect: CGRect) -> [UICollectionViewLayoutAttributes]? {
        let rows = rows(in: rect)
        let columns = columns(in: rect)
        var result: [UICollectionViewLayoutAttributes] = []
        result.reserveCapacity(rows.count * columns.count + rows.count + columns.count + 1)
        for row in rows {
            for column in columns {
                result.append(cellAttributes(row: row, column: column))
            }
            result.append(rowNumberAttributes(row: row))
        }
        for column in columns {
            result.append(headerAttributes(column: column))
        }
        result.append(cornerAttributes())
        return result
    }

    override func layoutAttributesForItem(at indexPath: IndexPath) -> UICollectionViewLayoutAttributes? {
        let cell = cell(forItem: indexPath.item)
        guard cell.row < rowCount, cell.column < columnCount else { return nil }
        return cellAttributes(row: cell.row, column: cell.column)
    }

    override func layoutAttributesForSupplementaryView(
        ofKind elementKind: String, at indexPath: IndexPath
    ) -> UICollectionViewLayoutAttributes? {
        switch elementKind {
        case Self.headerKind where indexPath.item < columnCount: headerAttributes(column: indexPath.item)
        case Self.rowNumberKind where indexPath.item < rowCount: rowNumberAttributes(row: indexPath.item)
        case Self.cornerKind: cornerAttributes()
        default: nil
        }
    }

    private func cellAttributes(row: Int, column: Int) -> UICollectionViewLayoutAttributes {
        let attributes = UICollectionViewLayoutAttributes(forCellWith: IndexPath(item: item(row: row, column: column), section: 0))
        attributes.frame = frame(row: row, column: column)
        return attributes
    }

    private func rowNumberAttributes(row: Int) -> UICollectionViewLayoutAttributes {
        let attributes = UICollectionViewLayoutAttributes(
            forSupplementaryViewOfKind: Self.rowNumberKind, with: IndexPath(item: row, section: 0))
        attributes.frame = CGRect(x: pinnedOrigin.x, y: headerHeight + CGFloat(row) * rowHeight, width: gutterWidth, height: rowHeight)
        attributes.zIndex = 10
        return attributes
    }

    private func headerAttributes(column: Int) -> UICollectionViewLayoutAttributes {
        let attributes = UICollectionViewLayoutAttributes(
            forSupplementaryViewOfKind: Self.headerKind, with: IndexPath(item: column, section: 0))
        attributes.frame = CGRect(
            x: gutterWidth + columnOffsets[column], y: pinnedOrigin.y, width: columnWidths[column], height: headerHeight)
        attributes.zIndex = 20
        return attributes
    }

    private func cornerAttributes() -> UICollectionViewLayoutAttributes {
        let attributes = UICollectionViewLayoutAttributes(
            forSupplementaryViewOfKind: Self.cornerKind, with: IndexPath(item: 0, section: 0))
        let pinned = pinnedOrigin
        attributes.frame = CGRect(x: pinned.x, y: pinned.y, width: gutterWidth, height: headerHeight)
        attributes.zIndex = 30
        return attributes
    }
}
#endif
