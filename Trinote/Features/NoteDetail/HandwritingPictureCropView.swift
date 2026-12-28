import SwiftUI

/// Crops and turns a picture on a handwriting note, as Photos does: drag a corner or an edge of the frame to cut the
/// picture down, or drag inside the frame to move it; the buttons below turn the picture a quarter turn. Done hands
/// the edit back to the editor.
struct HandwritingPictureCropView: View {
    /// The picture as it is drawn, upright.
    let picture: CGImage
    /// The picture as it shows on the note, which this opens with.
    let start: InkPictureEdit
    let onDone: (InkPictureEdit) -> Void

    private struct Drag {
        let handle: InkPictureEdit.CropHandle
        let start: CGRect
    }

    /// How far from a corner or an edge a touch still takes hold of it.
    private static let handleReach: CGFloat = 28
    /// The smallest the frame gets, in screen points.
    private static let minFrameSide: CGFloat = 44
    /// Room around the picture for the handles on its edges.
    private static let margin: CGFloat = 28

    @State private var edit: InkPictureEdit
    @State private var drag: Drag?
    @Environment(\.dismiss) private var dismiss

    init(picture: CGImage, start: InkPictureEdit, onDone: @escaping (InkPictureEdit) -> Void) {
        self.picture = picture
        self.start = start
        self.onDone = onDone
        _edit = State(initialValue: start)
    }

    private var pictureSize: CGSize {
        CGSize(width: max(1, picture.width), height: max(1, picture.height))
    }

    var body: some View {
        NavigationStack {
            GeometryReader { proxy in
                let area = CGRect(origin: .zero, size: proxy.size).insetBy(dx: Self.margin, dy: Self.margin)
                let shown = Self.fitted(edit.turnedSize(pictureSize), in: area)
                let frame = CGRect(
                    x: shown.minX + edit.crop.minX * shown.width,
                    y: shown.minY + edit.crop.minY * shown.height,
                    width: edit.crop.width * shown.width,
                    height: edit.crop.height * shown.height
                )
                ZStack(alignment: .topLeading) {
                    Color.black
                    turnedPicture(size: shown.size)
                        .offset(x: shown.minX, y: shown.minY)
                    Path { path in
                        path.addRect(shown)
                        path.addRect(frame)
                    }
                    .fill(Color.black.opacity(0.6), style: FillStyle(eoFill: true))
                    frameLines(frame)
                }
                .contentShape(Rectangle())
                .gesture(cropGesture(shown: shown, frame: frame))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(String(localized: "Picture", comment: "Picture crop screen: the picture being cropped"))
            }
            .background(Color.black.ignoresSafeArea())
            .navigationTitle(String(localized: "Crop and Rotate", comment: "Handwriting editor: crop or turn the selected picture"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbarContent }
        }
        .preferredColorScheme(.dark)
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button(String(localized: "Cancel", comment: "Dismiss sheet")) { dismiss() }
        }
        ToolbarItem(placement: .confirmationAction) {
            Button(String(localized: "Done", comment: "Picture crop screen: save the crop and turn")) {
                onDone(edit)
                dismiss()
            }
            .fontWeight(.semibold)
            .disabled(edit.isSame(as: start))
        }
        ToolbarItemGroup(placement: .bottomBar) {
            Button {
                edit.turnLeft()
            } label: {
                Label(String(localized: "Rotate Left", comment: "Handwriting editor: turn the selected picture a quarter turn to the left"), systemImage: "rotate.left")
            }
            Spacer()
            Button(String(localized: "Reset", comment: "Picture crop screen: undo the crop and turn")) {
                edit = InkPictureEdit()
            }
            .disabled(edit.isUnchanged)
            Spacer()
            Button {
                edit.turnRight()
            } label: {
                Label(String(localized: "Rotate Right", comment: "Picture crop screen: turn the picture a quarter turn to the right"), systemImage: "rotate.right")
            }
        }
    }

    /// The picture turned as `edit` turns it, filling `size`.
    private func turnedPicture(size: CGSize) -> some View {
        Image(decorative: picture, scale: 1)
            .resizable()
            .interpolation(.high)
            .frame(width: edit.isSideways ? size.height : size.width, height: edit.isSideways ? size.width : size.height)
            .rotationEffect(.degrees(Double(edit.quarterTurns) * 90))
            .frame(width: size.width, height: size.height)
    }

    /// The frame, its corners, and the rule-of-thirds lines while it is being dragged.
    private func frameLines(_ frame: CGRect) -> some View {
        ZStack(alignment: .topLeading) {
            if drag != nil {
                Path { path in
                    for third in [1.0 / 3, 2.0 / 3] {
                        path.move(to: CGPoint(x: frame.minX + frame.width * third, y: frame.minY))
                        path.addLine(to: CGPoint(x: frame.minX + frame.width * third, y: frame.maxY))
                        path.move(to: CGPoint(x: frame.minX, y: frame.minY + frame.height * third))
                        path.addLine(to: CGPoint(x: frame.maxX, y: frame.minY + frame.height * third))
                    }
                }
                .stroke(Color.white.opacity(0.5), lineWidth: 0.5)
            }
            Path { path in path.addRect(frame) }
                .stroke(Color.white, lineWidth: 1)
            Path { path in
                let arm = min(20, frame.width / 2, frame.height / 2)
                let inset: CGFloat = 1.5
                let corners: [(CGPoint, CGFloat, CGFloat)] = [
                    (CGPoint(x: frame.minX - inset, y: frame.minY - inset), 1, 1),
                    (CGPoint(x: frame.maxX + inset, y: frame.minY - inset), -1, 1),
                    (CGPoint(x: frame.minX - inset, y: frame.maxY + inset), 1, -1),
                    (CGPoint(x: frame.maxX + inset, y: frame.maxY + inset), -1, -1),
                ]
                for (corner, dx, dy) in corners {
                    path.move(to: CGPoint(x: corner.x + dx * arm, y: corner.y))
                    path.addLine(to: corner)
                    path.addLine(to: CGPoint(x: corner.x, y: corner.y + dy * arm))
                }
            }
            .stroke(Color.white, style: StrokeStyle(lineWidth: 3, lineCap: .square))
        }
    }

    private func cropGesture(shown: CGRect, frame: CGRect) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                if drag == nil {
                    guard let handle = InkPictureEdit.handle(at: value.startLocation, frame: frame, reach: Self.handleReach) else { return }
                    drag = Drag(handle: handle, start: edit.crop)
                }
                guard let drag, shown.width > 0, shown.height > 0 else { return }
                edit.crop = InkPictureEdit.dragged(
                    drag.start,
                    handle: drag.handle,
                    by: CGSize(width: value.translation.width / shown.width, height: value.translation.height / shown.height),
                    minSize: CGSize(width: min(1, Self.minFrameSide / shown.width), height: min(1, Self.minFrameSide / shown.height))
                )
            }
            .onEnded { _ in drag = nil }
    }

    /// The largest rectangle of `size`'s shape that fits in `area`, in its middle.
    static func fitted(_ size: CGSize, in area: CGRect) -> CGRect {
        guard size.width > 0, size.height > 0, area.width > 0, area.height > 0 else { return CGRect(origin: CGPoint(x: area.midX, y: area.midY), size: .zero) }
        let scale = min(area.width / size.width, area.height / size.height)
        let width = size.width * scale
        let height = size.height * scale
        return CGRect(x: area.midX - width / 2, y: area.midY - height / 2, width: width, height: height)
    }
}
