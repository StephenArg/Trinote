import SwiftUI

/// Trilium's handwriting settings: how the pen reacts and what fingers do, on this device, and the colours to pick
/// from, which Trilium shares with every device.
struct HandwritingSettingsSheet: View {
    let model: InkEditorModel
    /// Whether the server takes changes to the colours and the writing hand now.
    let canChangeShared: Bool
    /// Whether the server has those options at all (Trilium v0.109).
    let hasShared: Bool
    let onSaveShared: (HandwritingOptions) async throws -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var newColor = Color.red
    @State private var isSaving = false
    @State private var showsSaveError = false

    var body: some View {
        NavigationStack {
            Form {
                pressureSection
                Section {
                    Toggle(
                        String(localized: "Draw with Finger", comment: "Handwriting editor: one finger writes; off, only a pencil does"),
                        isOn: Binding(get: { model.fingerDrawing }, set: { model.fingerDrawing = $0 })
                    )
                    Toggle(
                        String(localized: "Two-Finger Tap to Undo", comment: "Handwriting setting"),
                        isOn: Binding(get: { model.twoFingerUndo }, set: { model.twoFingerUndo = $0 })
                    )
                }
                if hasShared {
                    // A phone's bar is as wide as its screen, whichever hand writes.
                    if AppDelegate.isPad { handSection }
                    colorsSection
                }
            }
            .navigationTitle(String(localized: "Handwriting Settings", comment: "Handwriting editor: title of the settings sheet"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if hasShared, canChangeShared, !model.options.palette.isEmpty { ToolbarItem(placement: .topBarLeading) { EditButton() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "Done", comment: "Close the file outline")) { dismiss() }
                }
            }
            .alert(String(localized: "Couldn't Save", comment: "Handwriting settings: the server didn't take a change"), isPresented: $showsSaveError) {
                Button(String(localized: "OK", comment: "Dismiss"), role: .cancel) {}
            } message: {
                Text(String(localized: "The change couldn't be saved on the server. Try again.", comment: "Handwriting settings: saving the colours or the writing hand failed"))
            }
        }
    }

    private var pressureSection: some View {
        Section {
            VStack(spacing: 6) {
                LabeledContent(String(localized: "Pressure Sensitivity", comment: "Handwriting editor")) {
                    Text((Double(model.sensitivity) / 100).formatted(.percent.precision(.fractionLength(0)))).monospacedDigit()
                }
                InkPressureSample(sensitivity: model.sensitivity)
                    .frame(height: 56)
                    .accessibilityHidden(true)
                Slider(
                    value: Binding(get: { Double(model.sensitivity) }, set: { model.sensitivity = Int($0.rounded()) }), in: 0...100, step: 5
                )
                .accessibilityLabel(String(localized: "Pressure Sensitivity", comment: "Handwriting editor"))
            }
        } footer: {
            Text(String(
                localized: "How much a pencil's pressure widens and narrows the pen. Strokes already written keep theirs.",
                comment: "Handwriting editor: what pressure sensitivity does"
            ))
        }
    }

    private var handSection: some View {
        Section {
            Toggle(
                String(localized: "Left-Handed", comment: "Handwriting setting"),
                isOn: Binding(get: { model.options.isLeftHanded }, set: { isLeft in change { $0.isLeftHanded = isLeft } })
            )
            .disabled(!canChangeShared || isSaving)
        } footer: {
            Text(String(localized: "Moves the tools to the right, away from the hand that writes. Shared with Trilium.", comment: "Handwriting settings: footer of Left-Handed"))
        }
    }

    private var colorsSection: some View {
        Section {
            ForEach(model.options.palette, id: \.self) { color in
                HStack(spacing: 12) {
                    Circle()
                        .fill(HandwritingColor.color(hex: color) ?? .clear)
                        .frame(width: 24, height: 24)
                        .overlay { Circle().strokeBorder(Color.primary.opacity(0.15)) }
                    Text(HandwritingToolNames.name(ofColor: color))
                }
            }
            .onDelete { offsets in changeColors { $0.remove(atOffsets: offsets) } }
            .onMove { from, to in changeColors { $0.move(fromOffsets: from, toOffset: to) } }
            .deleteDisabled(!canChangeShared || isSaving)
            .moveDisabled(!canChangeShared || isSaving)
            HStack {
                ColorPicker(String(localized: "New Color", comment: "Handwriting settings: the colour to add"), selection: $newColor, supportsOpacity: false)
                Button(String(localized: "Add", comment: "Add the caption")) {
                    guard let hex = HandwritingColor.hex(of: newColor) else { return }
                    changeColors { if !$0.contains(hex) { $0.append(hex) } }
                }
                .buttonStyle(.bordered)
                .disabled(HandwritingColor.hex(of: newColor).map(model.options.palette.contains) ?? true)
            }
            .disabled(!canChangeShared || isSaving)
            if model.options.colors != nil {
                Button(String(localized: "Reset to Default Colors", comment: "Handwriting settings")) { change { $0.colors = nil } }
                    .disabled(!canChangeShared || isSaving)
            }
        } header: {
            Text(String(localized: "Colors", comment: "Handwriting settings: the ink colours"))
        } footer: {
            Text(canChangeShared
                ? String(localized: "The colors of the pen and the highlighter, shared with Trilium. The pen also has the text color.", comment: "Handwriting settings: footer of Colors")
                : String(localized: "Connect to the server to change the colors.", comment: "Handwriting settings: footer of Colors while offline"))
        }
    }

    private func changeColors(_ edit: (inout [String]) -> Void) {
        var colors = model.options.palette
        edit(&colors)
        change { $0.colors = colors }
    }

    /// Shows the change at once, and takes it back if the server refuses it.
    private func change(_ edit: (inout HandwritingOptions) -> Void) {
        let before = model.options
        var changed = before
        edit(&changed)
        guard changed != before else { return }
        withAnimation { model.options = changed }
        isSaving = true
        Task {
            do {
                try await onSaveShared(changed)
            } catch {
                Log.api.error("Saving the handwriting options failed: \(error)")
                withAnimation { model.options = before }
                showsSaveError = true
            }
            isSaving = false
        }
    }
}

/// A stroke drawn with `sensitivity`: a wave pressed lightly at its ends and hardest in its middle.
private struct InkPressureSample: View {
    let sensitivity: Int

    private static let area = CGSize(width: 200, height: 40)
    private static let points: [Double] = (0...48).flatMap { index -> [Double] in
        let progress = Double(index) / 48
        return [10 + 180 * progress, 20 + 10 * sin(progress * 2 * .pi), 0.1 + 0.9 * sin(progress * .pi)]
    }

    var body: some View {
        Canvas { context, size in
            let scale = min(size.width / Self.area.width, size.height / Self.area.height)
            context.translateBy(x: (size.width - Self.area.width * scale) / 2, y: (size.height - Self.area.height * scale) / 2)
            context.scaleBy(x: scale, y: scale)
            let stroke = InkStroke(
                id: "sample", isHighlighter: false, color: nil, size: 4, simulatePressure: false, sensitivity: sensitivity, group: nil, points: Self.points
            )
            context.fill(Path(InkStrokeOutline.path(for: stroke)), with: .foreground)
        }
    }
}

/// Ink colours as SwiftUI's, and back.
enum HandwritingColor {
    static func color(hex: String) -> Color? {
        InkColor.cgColor(hex).map { Color(cgColor: $0) }
    }

    /// `#rrggbb`, as Trilium saves a custom colour.
    static func hex(of color: Color) -> String? {
        var red: CGFloat = 0
        var green: CGFloat = 0
        var blue: CGFloat = 0
        guard UIColor(color).getRed(&red, green: &green, blue: &blue, alpha: nil) else { return nil }
        func byte(_ value: CGFloat) -> Int { Int((min(1, max(0, value)) * 255).rounded()) }
        return String(format: "#%02x%02x%02x", byte(red), byte(green), byte(blue))
    }
}
