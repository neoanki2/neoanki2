import NeoAnkiApplication
import NeoAnkiCore
import SwiftUI

struct AvailabilityRuleEditor: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Binding var rule: CardSetupAvailabilityDraft
    let fields: [ItemTypeFieldDraft]
    let depth: Int
    @State private var identityState: AvailabilityRuleEditorIdentityState

    private enum Combination: String, CaseIterable {
        case all, any
    }

    init(
        rule: Binding<CardSetupAvailabilityDraft>,
        fields: [ItemTypeFieldDraft],
        depth: Int
    ) {
        _rule = rule
        self.fields = fields
        self.depth = depth
        let childCount: Int = switch rule.wrappedValue {
        case let .all(children), let .any(children): children.count
        case .fieldPresent, .fieldAbsent: 0
        }
        _identityState = State(initialValue: .init(childCount: childCount))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            switch rule {
            case .fieldPresent, .fieldAbsent:
                leafEditor
                Button("Add another rule", systemImage: "plus") {
                    identityState = .init(childCount: 2)
                    rule = .all([rule, .fieldPresent(fields.first?.id)])
                }
                .frame(
                    minWidth: CardSetupEditorLayoutMetrics.minimumTouchTarget,
                    minHeight: CardSetupEditorLayoutMetrics.minimumTouchTarget
                )
            case let .all(children), let .any(children):
                combinationPicker
                ForEach(Array(zip(identityState.childIDs, children)), id: \.0) { childID, child in
                    VStack(alignment: .leading, spacing: 8) {
                        AnyView(AvailabilityRuleEditor(
                            rule: childBinding(childID, fallback: child),
                            fields: fields,
                            depth: depth + 1
                        ))
                        Button("Remove rule", systemImage: "minus.circle", role: .destructive) {
                            removeChild(childID)
                        }
                        .frame(
                            minWidth: CardSetupEditorLayoutMetrics.minimumTouchTarget,
                            minHeight: CardSetupEditorLayoutMetrics.minimumTouchTarget
                        )
                    }
                    .padding(
                        .leading,
                        CardSetupEditorLayoutMetrics.availabilityIndentationIncrement(
                            parentDepth: depth
                        )
                    )
                }
                Button("Add rule", systemImage: "plus") { appendChild() }
                    .frame(
                        minWidth: CardSetupEditorLayoutMetrics.minimumTouchTarget,
                        minHeight: CardSetupEditorLayoutMetrics.minimumTouchTarget
                    )
            }
        }
        .onChange(of: childCount, initial: true) { _, count in
            guard identityState.childIDs.count != count else { return }
            identityState.reconcile(childCount: count)
        }
    }

    private var childCount: Int {
        switch rule {
        case let .all(children), let .any(children): children.count
        case .fieldPresent, .fieldAbsent: 0
        }
    }

    @ViewBuilder
    private var combinationPicker: some View {
        if CardSetupEditorLayoutMetrics.usesVerticalAvailabilityControls(
            isAccessibilitySize: dynamicTypeSize.isAccessibilitySize,
            availableWidth: nil
        ) {
            Picker("Match", selection: combinationBinding) {
                Text("All rules").tag(Combination.all)
                Text("Any rule").tag(Combination.any)
            }
            .pickerStyle(.menu)
            .accessibilityIdentifier(ItemTypeStudioAccessibilityID.availabilityCombination)
            .frame(minHeight: CardSetupEditorLayoutMetrics.minimumTouchTarget)
        } else {
            Picker("Match", selection: combinationBinding) {
                Text("All rules").tag(Combination.all)
                Text("Any rule").tag(Combination.any)
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier(ItemTypeStudioAccessibilityID.availabilityCombination)
            .frame(minHeight: CardSetupEditorLayoutMetrics.minimumTouchTarget)
        }
    }

    private var leafEditor: some View {
        AvailabilityControlsLayout(
            isAccessibilitySize: dynamicTypeSize.isAccessibilitySize,
            spacing: 8
        ) {
            leafControls
        }
    }

    @ViewBuilder
    private var leafControls: some View {
        Picker("Field", selection: leafFieldBinding) {
            if fields.isEmpty { Text("Choose a field").tag(Optional<UUID>.none) }
            ForEach(fields) { Text($0.name).tag(Optional($0.id)) }
        }
        .frame(
            maxWidth: .infinity,
            minHeight: CardSetupEditorLayoutMetrics.minimumTouchTarget,
            alignment: .leading
        )
        Picker("Condition", selection: leafPresenceBinding) {
            Text("Is present").tag(true)
            Text("Is absent").tag(false)
        }
        .frame(
            maxWidth: .infinity,
            minHeight: CardSetupEditorLayoutMetrics.minimumTouchTarget,
            alignment: .leading
        )
    }

    private var leafFieldBinding: Binding<UUID?> {
        Binding(
            get: {
                switch rule {
                case let .fieldPresent(id), let .fieldAbsent(id): return id
                case .all, .any: return nil
                }
            },
            set: { id in
                let present = leafPresenceBinding.wrappedValue
                rule = present ? .fieldPresent(id) : .fieldAbsent(id)
            }
        )
    }

    private var leafPresenceBinding: Binding<Bool> {
        Binding(
            get: {
                if case .fieldAbsent = rule { return false }
                return true
            },
            set: { present in
                let id = leafFieldBinding.wrappedValue
                rule = present ? .fieldPresent(id) : .fieldAbsent(id)
            }
        )
    }

    private var combinationBinding: Binding<Combination> {
        Binding(
            get: {
                if case .any = rule { return .any }
                return .all
            },
            set: { combination in
                let children: [CardSetupAvailabilityDraft]
                switch rule {
                case let .all(values), let .any(values): children = values
                case .fieldPresent, .fieldAbsent: children = [rule]
                }
                rule = combination == .all ? .all(children) : .any(children)
            }
        )
    }

    private func childBinding(
        _ childID: UUID,
        fallback: CardSetupAvailabilityDraft
    ) -> Binding<CardSetupAvailabilityDraft> {
        Binding(
            get: {
                guard let index = identityState.childIDs.firstIndex(of: childID) else {
                    return fallback
                }
                switch rule {
                case let .all(children), let .any(children):
                    return children.indices.contains(index) ? children[index] : fallback
                case .fieldPresent, .fieldAbsent: return fallback
                }
            },
            set: { child in
                guard let index = identityState.childIDs.firstIndex(of: childID) else {
                    return
                }
                switch rule {
                case var .all(children):
                    guard children.indices.contains(index) else { return }
                    children[index] = child
                    rule = .all(children)
                case var .any(children):
                    guard children.indices.contains(index) else { return }
                    children[index] = child
                    rule = .any(children)
                case .fieldPresent, .fieldAbsent: return
                }
            }
        )
    }

    private func appendChild() {
        switch rule {
        case var .all(children):
            _ = identityState.appendChild()
            children.append(.fieldPresent(fields.first?.id))
            rule = .all(children)
        case var .any(children):
            _ = identityState.appendChild()
            children.append(.fieldPresent(fields.first?.id))
            rule = .any(children)
        case .fieldPresent, .fieldAbsent:
            identityState = .init(childCount: 2)
            rule = .all([rule, .fieldPresent(fields.first?.id)])
        }
    }

    private func removeChild(_ childID: UUID) {
        guard let index = identityState.removeChild(id: childID) else { return }
        switch rule {
        case var .all(children):
            guard children.indices.contains(index) else { return }
            children.remove(at: index)
            rule = .all(children)
        case var .any(children):
            guard children.indices.contains(index) else { return }
            children.remove(at: index)
            rule = .any(children)
        case .fieldPresent, .fieldAbsent:
            break
        }
    }
}

/// Places the two Availability leaf controls without constructing duplicate
/// bound Pickers. `ViewThatFits` evaluates both candidate branches, which can
/// keep AppKit picker projections invalidating AttributeGraph while a nested
/// rule is lazily mounted or scrolled. A custom layout keeps one semantic and
/// binding identity per control while retaining the same responsive geometry.
private struct AvailabilityControlsLayout: Layout {
    let isAccessibilitySize: Bool
    let spacing: CGFloat

    func sizeThatFits(
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) -> CGSize {
        guard !subviews.isEmpty else { return .zero }
        let horizontalIntrinsicWidth = intrinsicWidth(subviews: subviews, isVertical: false)
        let width = finiteWidth(proposal.width) ?? horizontalIntrinsicWidth
        let isVertical = usesVerticalLayout(availableWidth: width)

        if isVertical {
            let heights = subviews.map {
                $0.sizeThatFits(ProposedViewSize(width: width, height: nil)).height
            }
            return CGSize(
                width: width,
                height: heights.reduce(0, +) + spacing * CGFloat(max(0, subviews.count - 1))
            )
        }

        let childWidth = max(0, (width - spacing * CGFloat(max(0, subviews.count - 1)))
            / CGFloat(subviews.count))
        let height = subviews.map {
            $0.sizeThatFits(ProposedViewSize(width: childWidth, height: nil)).height
        }.max() ?? 0
        return CGSize(width: width, height: height)
    }

    func placeSubviews(
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) {
        guard !subviews.isEmpty else { return }
        if usesVerticalLayout(availableWidth: bounds.width) {
            var y = bounds.minY
            for subview in subviews {
                let size = subview.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
                subview.place(
                    at: CGPoint(x: bounds.minX, y: y),
                    anchor: .topLeading,
                    proposal: ProposedViewSize(width: bounds.width, height: size.height)
                )
                y += size.height + spacing
            }
            return
        }

        let childWidth = max(0, (bounds.width - spacing * CGFloat(max(0, subviews.count - 1)))
            / CGFloat(subviews.count))
        for (index, subview) in subviews.enumerated() {
            subview.place(
                at: CGPoint(
                    x: bounds.minX + CGFloat(index) * (childWidth + spacing),
                    y: bounds.minY
                ),
                anchor: .topLeading,
                proposal: ProposedViewSize(width: childWidth, height: bounds.height)
            )
        }
    }

    private func usesVerticalLayout(availableWidth: CGFloat?) -> Bool {
        CardSetupEditorLayoutMetrics.usesVerticalAvailabilityControls(
            isAccessibilitySize: isAccessibilitySize,
            availableWidth: availableWidth
        )
    }

    private func finiteWidth(_ width: CGFloat?) -> CGFloat? {
        guard let width, width.isFinite else { return nil }
        return max(0, width)
    }

    private func intrinsicWidth(subviews: Subviews, isVertical: Bool) -> CGFloat {
        let widths = subviews.map { $0.sizeThatFits(.unspecified).width }
        if isVertical { return widths.max() ?? 0 }
        return widths.reduce(0, +) + spacing * CGFloat(max(0, subviews.count - 1))
    }
}

/// Ephemeral identities for recursive Availability rows. They are deliberately
/// editor-only so the persisted condition tree remains unchanged, while a row
/// being torn down cannot accidentally write through the index of its new
/// neighbor after a first/last removal.
public struct AvailabilityRuleEditorIdentityState: Equatable, Sendable {
    public private(set) var childIDs: [UUID]

    public init(childCount: Int) {
        childIDs = (0..<max(0, childCount)).map { _ in UUID() }
    }

    @discardableResult
    public mutating func appendChild() -> UUID {
        let id = UUID()
        childIDs.append(id)
        return id
    }

    @discardableResult
    public mutating func removeChild(id: UUID) -> Int? {
        guard let index = childIDs.firstIndex(of: id) else { return nil }
        childIDs.remove(at: index)
        return index
    }

    public mutating func reconcile(childCount: Int) {
        let count = max(0, childCount)
        if childIDs.count > count {
            childIDs.removeLast(childIDs.count - count)
        } else {
            while childIDs.count < count { _ = appendChild() }
        }
    }
}
