import Foundation

#if os(macOS)
import AppKit
#endif

/// How tall the grid's rows are. The text keeps its size; only the space around it changes.
enum GridDensity: String, CaseIterable, Identifiable {
    case compact
    case regular
    case comfortable

    var id: Self { self }

    var rowHeight: CGFloat {
        #if os(macOS)
        switch self {
        case .compact: 18
        case .regular: 22
        case .comfortable: 28
        }
        #elseif os(visionOS)
        switch self {
        case .compact: 36
        case .regular: 44
        case .comfortable: 52
        }
        #else
        switch self {
        case .compact: 28
        case .regular: 34
        case .comfortable: 44
        }
        #endif
    }

    var title: LocalizedStringResource {
        switch self {
        case .compact: "Compact"
        case .regular: "Regular"
        case .comfortable: "Comfortable"
        }
    }
}

/// How the grid looks: chosen in the View menu and kept in the app's user defaults.
struct GridAppearance: Equatable {
    static let densityKey = "GridDensity"
    static let alternatesRowsKey = "GridAlternatesRows"

    var density = GridDensity.regular
    /// Zebra stripes instead of a hairline under each row.
    var alternatesRows = false

    #if os(macOS)
    var gridStyle: NSTableView.GridLineStyle {
        alternatesRows ? [.solidVerticalGridLineMask] : [.solidVerticalGridLineMask, .solidHorizontalGridLineMask]
    }
    #endif
}
