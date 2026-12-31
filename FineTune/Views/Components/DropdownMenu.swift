// FineTune/Views/Components/DropdownMenu.swift
import SwiftUI

/// A reusable dropdown menu component with height restriction support
struct DropdownMenu<Item: Identifiable, Label: View, ItemContent: View>: View where Item.ID: Hashable {
    let items: [Item]
    let selectedItem: Item?
    let maxVisibleItems: Int?
    let width: CGFloat
    let popoverWidth: CGFloat?
    let onSelect: (Item) -> Void
    @ViewBuilder let label: (Item?) -> Label
    @ViewBuilder let itemContent: (Item, Bool) -> ItemContent

    @State private var isExpanded = false
    @State private var isButtonHovered = false

    @Environment(\.appearancePreference) private var appearancePreference

    // Configuration
    private let itemHeight: CGFloat = 24
    private let itemSpacing: CGFloat = 2
    private let verticalPadding: CGFloat = 12  // 6 top + 6 bottom
    private let cornerRadius: CGFloat = DesignTokens.Radius.menu
    private let animationDuration: Double = 0.15

    private var effectivePopoverWidth: CGFloat {
        popoverWidth ?? width
    }

    private var menuHeight: CGFloat {
        let itemCount = CGFloat(items.count)
        let totalSpacing = itemSpacing * Swift.max(0, itemCount - 1)
        if let maxItems = maxVisibleItems {
            let visibleCount = min(itemCount, CGFloat(maxItems))
            let visibleSpacing = itemSpacing * Swift.max(0, visibleCount - 1)
            return visibleCount * itemHeight + visibleSpacing + verticalPadding
        }
        return itemCount * itemHeight + totalSpacing + verticalPadding
    }

    // MARK: - Trigger Button
    private var triggerButton: some View {
        Button {
            withAnimation(DesignTokens.Animation.toggle) {
                isExpanded.toggle()
            }
        } label: {
            HStack {
                label(selectedItem)
                    .font(.subheadline)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: 4)

                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .capsuleTrigger(isHovered: isButtonHovered)
            .frame(width: width)
        }
        .buttonStyle(.plain)
        .onHover { isButtonHovered = $0 }
        .animation(DesignTokens.Animation.hover, value: isButtonHovered)
    }

    // MARK: - Body
    var body: some View {
        triggerButton
            .background(
                PopoverHost(
                    isPresented: $isExpanded,
                    preferredColorScheme: appearancePreference.swiftUIColorScheme,
                    nsAppearance: appearancePreference.nsAppearance
                ) {
                    DropdownContentView(
                        items: items,
                        selectedItem: selectedItem,
                        width: effectivePopoverWidth,
                        menuHeight: menuHeight,
                        itemHeight: itemHeight,
                        itemSpacing: itemSpacing,
                        cornerRadius: cornerRadius,
                        onSelect: { item in
                            onSelect(item)
                            withAnimation(.easeOut(duration: animationDuration)) {
                                isExpanded = false
                            }
                        },
                        itemContent: itemContent
                    )
                }
            )
    }
}

// MARK: - Dropdown Content View

private struct DropdownContentView<Item: Identifiable, ItemContent: View>: View where Item.ID: Hashable {
    let items: [Item]
    let selectedItem: Item?
    let width: CGFloat
    let menuHeight: CGFloat
    let itemHeight: CGFloat
    let itemSpacing: CGFloat
    let cornerRadius: CGFloat
    let onSelect: (Item) -> Void
    @ViewBuilder let itemContent: (Item, Bool) -> ItemContent

    var body: some View {
        ScrollView(.vertical) {
            LazyVStack(spacing: itemSpacing) {
                ForEach(items) { item in
                    DropdownMenuItem(
                        item: item,
                        isSelected: selectedItem?.id == item.id,
                        itemHeight: itemHeight,
                        onSelect: onSelect,
                        itemContent: itemContent
                    )
                    .id(item.id)
                }
            }
            .padding(.vertical, 6)
            .padding(.horizontal, DesignTokens.Dimensions.rowInset)
            .scrollTargetLayout()
        }
        .scrollIndicators(.hidden)
        .scrollPosition(id: .constant(selectedItem?.id), anchor: .center)
        .frame(width: width, height: menuHeight)
        .menuPanelBackground()
    }
}

// MARK: - Dropdown Menu Item (with hover tracking)

private struct DropdownMenuItem<Item: Identifiable, ItemContent: View>: View where Item.ID: Hashable {
    let item: Item
    let isSelected: Bool
    let itemHeight: CGFloat
    let onSelect: (Item) -> Void
    @ViewBuilder let itemContent: (Item, Bool) -> ItemContent

    @State private var isHovered = false

    var body: some View {
        Button {
            onSelect(item)
        } label: {
            itemContent(item, isSelected)
                .font(.subheadline)
                .foregroundStyle(isHovered ? DesignTokens.Colors.menuHighlightText : Color.primary)
                .padding(.horizontal, 8)
                .frame(height: itemHeight)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: DesignTokens.Radius.menuItem, style: .continuous)
                        .fill(isHovered ? DesignTokens.Colors.menuHighlight : Color.clear)
                )
                .contentShape(Rectangle())
                .environment(\.menuItemIsHighlighted, isHovered)
        }
        .buttonStyle(.plain)
        .whenHovered { isHovered = $0 }
    }
}

// MARK: - Grouped Dropdown Menu

/// A dropdown menu with section headers for grouped/categorized items
struct GroupedDropdownMenu<Section: Identifiable & Hashable, Item: Identifiable, Label: View, ItemContent: View>: View
    where Item.ID: Hashable {

    let sections: [Section]
    let itemsForSection: (Section) -> [Item]
    let sectionTitle: (Section) -> String
    let selectedItem: Item?
    let maxHeight: CGFloat
    let width: CGFloat
    let popoverWidth: CGFloat?
    let onSelect: (Item) -> Void
    @ViewBuilder let label: (Item?) -> Label
    @ViewBuilder let itemContent: (Item, Bool) -> ItemContent

    @State private var isExpanded = false
    @State private var isButtonHovered = false

    @Environment(\.appearancePreference) private var appearancePreference

    // Configuration
    private let itemHeight: CGFloat = 24
    private let sectionHeaderHeight: CGFloat = 24
    private let cornerRadius: CGFloat = DesignTokens.Radius.menu
    private let animationDuration: Double = 0.15

    private var effectivePopoverWidth: CGFloat {
        popoverWidth ?? width
    }

    // MARK: - Trigger Button
    private var triggerButton: some View {
        Button {
            withAnimation(DesignTokens.Animation.toggle) {
                isExpanded.toggle()
            }
        } label: {
            HStack {
                label(selectedItem)
                    .font(.subheadline)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: 4)

                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .capsuleTrigger(isHovered: isButtonHovered)
            .frame(width: width)
        }
        .buttonStyle(.plain)
        .onHover { isButtonHovered = $0 }
        .animation(DesignTokens.Animation.hover, value: isButtonHovered)
    }

    // MARK: - Body
    var body: some View {
        triggerButton
            .background(
                PopoverHost(
                    isPresented: $isExpanded,
                    preferredColorScheme: appearancePreference.swiftUIColorScheme,
                    nsAppearance: appearancePreference.nsAppearance
                ) {
                    GroupedDropdownContentView(
                        sections: sections,
                        itemsForSection: itemsForSection,
                        sectionTitle: sectionTitle,
                        selectedItem: selectedItem,
                        width: effectivePopoverWidth,
                        maxHeight: maxHeight,
                        itemHeight: itemHeight,
                        sectionHeaderHeight: sectionHeaderHeight,
                        cornerRadius: cornerRadius,
                        onSelect: { item in
                            onSelect(item)
                            withAnimation(.easeOut(duration: animationDuration)) {
                                isExpanded = false
                            }
                        },
                        itemContent: itemContent
                    )
                }
            )
    }
}

// MARK: - Grouped Dropdown Content View

private struct GroupedDropdownContentView<Section: Identifiable & Hashable, Item: Identifiable, ItemContent: View>: View
    where Item.ID: Hashable {

    let sections: [Section]
    let itemsForSection: (Section) -> [Item]
    let sectionTitle: (Section) -> String
    let selectedItem: Item?
    let width: CGFloat
    let maxHeight: CGFloat
    let itemHeight: CGFloat
    let sectionHeaderHeight: CGFloat
    let cornerRadius: CGFloat
    let onSelect: (Item) -> Void
    @ViewBuilder let itemContent: (Item, Bool) -> ItemContent

    var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(sections) { section in
                    // Section header
                    Text(sectionTitle(section))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 10)
                        .padding(.top, section.id == sections.first?.id ? 2 : 8)
                        .padding(.bottom, 2)
                        .frame(height: sectionHeaderHeight, alignment: .bottomLeading)

                    // Items in section
                    ForEach(itemsForSection(section)) { item in
                        DropdownMenuItem(
                            item: item,
                            isSelected: selectedItem?.id == item.id,
                            itemHeight: itemHeight,
                            onSelect: onSelect,
                            itemContent: itemContent
                        )
                    }
                }
            }
            .padding(DesignTokens.Dimensions.rowInset)
        }
        .scrollIndicators(.hidden)
        .frame(width: width)
        .frame(maxHeight: maxHeight)
        .menuPanelBackground()
    }
}
