import SwiftUI

struct MenuPanelView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var updates: UpdateController
    var onOpenEditor: () -> Void
    var onOpenPreferences: () -> Void
    var onViewUpdate: () -> Void
    var onQuit: () -> Void
    var onPreviewChange: () -> Void

    @State private var previewedLayerID: UUID?
    @State private var hoveredLayerID: UUID?

    private static let width: CGFloat = 460
    private static let inset: CGFloat = 14
    /// Lines up plain text with the text inside rows and tiles.
    fileprivate static let textInset: CGFloat = 8
    fileprivate static let cornerRadius = DS.Radius.field
    /// The space AppKit adds above and below a menu's items.
    private static let menuPadding: CGFloat = 5

    // A profile can work entirely from Base mappings, with no triggered layer.
    private var layers: [Layer] {
        let triggered = model.profile.triggeredLayers
        guard triggered.isEmpty, let base = model.profile.baseLayer else { return triggered }
        let isEmpty = model.liveMappings(for: base).isEmpty && model.liveGestures(for: base).isEmpty
        return isEmpty ? [] : [base]
    }

    private var previewedLayer: Layer? {
        layers.first { $0.id == previewedLayerID } ?? layers.first
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Self.inset) {
            header

            if model.isTrusted {
                if model.isEnabled, let problem = model.problem { problemNotice(problem) }
                if let previewedLayer { preview(previewedLayer) }
                if model.profiles.count > 1 { profiles }
            } else {
                permissionNotice
            }

            if case let .available(version) = updates.status { updateRow(version) }

            footer
        }
        .padding(.horizontal, Self.inset)
        .padding(.vertical, Self.inset - Self.menuPadding)
        .frame(width: Self.width)
        .onChange(of: previewedLayerID) { onPreviewChange() }
    }

    private var header: some View {
        HStack(spacing: 9) {
            AppMark(size: 24)
                .opacity(model.isActive ? 1 : 0.45)

            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) {
                    Text(AppIdentity.displayName).font(DS.Typography.title)
                    if model.license.hasProAccess { ProBadge() }
                }
                Text(statusText)
                    .font(DS.Typography.label)
                    .foregroundStyle(DS.Ink.tertiary)
            }

            Spacer(minLength: 8)

            AppSwitch(
                isOn: Binding(
                    get: { model.isEnabled },
                    set: { model.isEnabled = $0 }),
                label: "Enable \(AppIdentity.displayName)",
                isEnabled: model.isTrusted)
        }
        .padding(.horizontal, Self.textInset)
    }

    private var statusText: String {
        guard model.isTrusted else { return "Needs Accessibility access" }
        guard model.isEnabled else { return "Off" }
        return model.problem?.status ?? "On"
    }

    private func preview(_ layer: Layer) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 4) {
                // Long names collapse to their trigger keys.
                ViewThatFits(in: .horizontal) {
                    layerTabs(selected: layer, showsNames: true)
                    layerTabs(selected: layer, showsNames: false)
                }
                Spacer(minLength: 8)
                Text(detail(for: layer))
                    .font(DS.Typography.mono)
                    .foregroundStyle(DS.Ink.tertiary)
                    .fixedSize()
                    .padding(.trailing, Self.textInset)
            }

            KeyboardLayoutView(
                mappings: model.liveMappings(for: layer),
                triggerKey: layer.trigger?.key,
                width: Self.width - Self.inset * 2,
                isInteractive: false
            )

            swipes(model.liveGestures(for: layer))
        }
    }

    @ViewBuilder
    private func swipes(_ mappings: [String: LayerMapping]) -> some View {
        let assigned = TrackpadGesture.allCases.filter { mappings[$0.rawValue] != nil }
        if !assigned.isEmpty {
            let columns = Array(
                repeating: GridItem(.flexible(), spacing: 8), count: min(assigned.count, 2))
            LazyVGrid(columns: columns, spacing: 8) {
                ForEach(assigned, id: \.self) { gesture in
                    if let mapping = mappings[gesture.rawValue] {
                        SwipeTile(gesture: gesture, mapping: mapping)
                    }
                }
            }
        }
    }

    private func layerTabs(selected: Layer, showsNames: Bool) -> some View {
        HStack(spacing: 4) {
            ForEach(layers) { layer in
                let isSelected = layer.id == selected.id
                Button {
                    previewedLayerID = layer.id
                } label: {
                    HStack(spacing: 6) {
                        if let trigger = layer.trigger { Text(trigger.keyboardLabel) }
                        if showsNames || isSelected { Text(layer.name) }
                    }
                    .font(DS.Typography.label)
                    .foregroundStyle(isSelected ? DS.Ink.primary : DS.Ink.secondary)
                    .lineLimit(1)
                    .padding(.horizontal, Self.textInset)
                    .frame(height: 26)
                    .background {
                        if layers.count > 1 && (isSelected || layer.id == hoveredLayerID) {
                            RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
                                .fill(isSelected ? DS.Selection.fill : DS.Selection.hover)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { hoveredLayerID = $0 ? layer.id : nil }
                .accessibilityLabel(layer.name)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
    }

    private func detail(for layer: Layer) -> String {
        let keys = model.liveMappings(for: layer).count
        if keys > 0 { return "\(keys) key\(keys == 1 ? "" : "s")" }
        return layer.outputMode.injectsHyper ? "Hyper" : "Normal keys"
    }

    private var profiles: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text("Profiles")
                .sectionLabel()
                .padding(.leading, Self.textInset)
                .padding(.bottom, 4)

            ForEach(model.profiles) { profile in
                SidebarRow(
                    title: profile.name,
                    isSelected: profile.id == model.activeProfileID,
                    height: 28,
                    cornerRadius: Self.cornerRadius,
                    action: { model.selectProfile(profile.id) },
                    leading: { EmptyView() },
                    trailing: {
                        if profile.id == model.activeProfileID {
                            Image(systemName: "checkmark")
                                .font(.system(size: DS.Icon.small, weight: .semibold))
                        }
                    })
            }
        }
    }

    private var permissionNotice: some View {
        VStack(alignment: .leading, spacing: 7) {
            Label("Accessibility access required", systemImage: "exclamationmark.triangle.fill")
                .font(DS.Typography.body.weight(.medium))
                .foregroundStyle(DS.Signal.warning)

            Text(
                "\(AppIdentity.displayName) needs Accessibility access to remap keys. Enable it in System Settings to start using your profiles."
            )
            .font(DS.Typography.label)
            .foregroundStyle(DS.Ink.secondary)
            .fixedSize(horizontal: false, vertical: true)

            PrimaryButton(title: "Open System Settings", action: model.openAccessibilitySettings)
                .padding(.top, 2)
        }
    }

    private func problemNotice(_ problem: TenuoProblem) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Label(problem.headline, systemImage: "exclamationmark.triangle.fill")
                .font(DS.Typography.body.weight(.medium))
                .foregroundStyle(DS.Signal.warning)

            Text(problem.explanation)
                .font(DS.Typography.label)
                .foregroundStyle(DS.Ink.secondary)
                .fixedSize(horizontal: false, vertical: true)

            PrimaryButton(title: "Report a Problem…", action: model.reportProblem)
                .padding(.top, 2)
        }
        .padding(.horizontal, Self.textInset)
    }

    private func updateRow(_ version: String) -> some View {
        HStack(spacing: 8) {
            Circle()
                .fill(DS.Signal.ok)
                .frame(width: 6, height: 6)
            Text("Version \(version) is available")
                .font(DS.Typography.body)
                .foregroundStyle(DS.Ink.primary)
            Spacer(minLength: 8)
            PrimaryButton(title: "View update…", action: onViewUpdate)
        }
    }

    private var footer: some View {
        HStack(spacing: 8) {
            MenuButton(title: "Edit layers…", fillsWidth: true, action: onOpenEditor)
            MenuButton(title: "Settings…", action: onOpenPreferences)
            MenuButton(title: "Quit", action: onQuit)
        }
    }
}

private struct MenuButton: View {
    let title: String
    var fillsWidth = false
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(DS.Typography.label)
                .foregroundStyle(DS.Ink.primary)
                .padding(.horizontal, 16)
                .frame(maxWidth: fillsWidth ? .infinity : nil)
                .frame(height: DS.Metrics.controlHeight)
                .background(
                    isHovering ? DS.Surface.raisedHover : DS.Surface.raised,
                    in: RoundedRectangle(
                        cornerRadius: MenuPanelView.cornerRadius, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .animation(DS.Motion.hover, value: isHovering)
    }
}

private struct SwipeTile: View {
    let gesture: TrackpadGesture
    let mapping: LayerMapping

    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: gesture.symbol).frame(width: 12)
                Text(gesture.title).fixedSize()
            }
            .foregroundStyle(DS.Ink.secondary)
            Spacer(minLength: 0)
            if let icon = mapping.action?.macAction?.icon {
                Image(nsImage: icon).resizable().scaledToFit().frame(width: 16, height: 16)
            }
            Text(mapping.keyboardLabel)
                .foregroundStyle(DS.Ink.primary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .font(DS.Typography.label)
        .padding(.horizontal, MenuPanelView.textInset)
        .frame(height: 32)
        .background(
            DS.Surface.raised,
            in: RoundedRectangle(cornerRadius: MenuPanelView.cornerRadius, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}
