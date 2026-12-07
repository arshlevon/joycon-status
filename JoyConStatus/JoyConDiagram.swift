import SwiftUI

/// The live button view of one Joy-Con, redrawn as its buttons and stick change. Reading the
/// input here, and not in the card, keeps the rest of the screen from redrawing with every report.
struct LiveJoyConDiagram: View {
    let monitor: JoyConMonitor
    let side: JoyConSide

    var body: some View {
        JoyConDiagram(side: side, input: monitor.input(side))
    }
}

/// A simple front view of a Joy-Con 2, its rail beside it: each button lights up while it is
/// pressed, and the stick's cap follows the stick.
///
/// Drawn in a 120 × 350 point grid: the shoulder buttons on top (y 0-40), the body below
/// (100 wide, 300 tall), the rail with SL and SR on its inner side.
struct JoyConDiagram: View {
    let side: JoyConSide
    let input: JoyConInput

    private static let size = CGSize(width: 120, height: 350)

    /// How large the grid is drawn.
    #if os(macOS)
    private let scale: CGFloat = 1.0
    #else
    private let scale: CGFloat = 1.3
    #endif

    var body: some View {
        ZStack(alignment: .topLeading) {
            shell
            rail
            shoulders
            if side == .left { leftControls } else { rightControls }
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .scaleEffect(scale, anchor: .topLeading)
        .frame(width: Self.size.width * scale, height: Self.size.height * scale,
               alignment: .topLeading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(side.title) buttons")
        .accessibilityValue(accessibilityValue)
        .accessibilityAddTraits(.updatesFrequently)
    }

    // MARK: Parts

    /// x for the left Joy-Con's layout, mirrored for the right one (rail on its left).
    private func mx(_ x: CGFloat) -> CGFloat {
        side == .left ? x : Self.size.width - x
    }

    /// The Joy-Con's body: rounded on the outer side.
    private var shell: some View {
        let outer: CGFloat = 50, inner: CGFloat = 10
        let shape = side == .left
            ? UnevenRoundedRectangle(topLeadingRadius: outer, bottomLeadingRadius: outer,
                                     bottomTrailingRadius: inner, topTrailingRadius: inner,
                                     style: .continuous)
            : UnevenRoundedRectangle(topLeadingRadius: inner, bottomLeadingRadius: inner,
                                     bottomTrailingRadius: outer, topTrailingRadius: outer,
                                     style: .continuous)
        return shape
            .fill(Color.primary.opacity(0.04))
            .overlay(shape.stroke(Color.primary.opacity(0.22), lineWidth: 1.5))
            .frame(width: 100, height: 300)
            .position(x: mx(50), y: 194)
    }

    private var rail: some View {
        ZStack {
            Capsule()
                .fill(side.color.opacity(0.28))
                .frame(width: 14, height: 246)
                .position(x: mx(113), y: 195)
            // Held sideways, the rail is on top: SL on the left end, SR on the right.
            let slY: CGFloat = side == .left ? 121 : 269
            let srY: CGFloat = side == .left ? 269 : 121
            railButton("SL", pressed: input.buttons.contains(.sl))
                .position(x: mx(113), y: slY)
            railButton("SR", pressed: input.buttons.contains(.sr))
                .position(x: mx(113), y: srY)
        }
    }

    private func railButton(_ name: String, pressed: Bool) -> some View {
        PadButton(pressed: pressed, shape: Capsule(), width: 10, height: 50) {
            Text(name)
                .font(.system(size: 8, weight: .bold, design: .rounded))
                .fixedSize()
                .rotationEffect(.degrees(side == .left ? 90 : -90))
        }
    }

    private var shoulders: some View {
        let (bumper, trigger, bumperName, triggerName): (JoyConButtons, JoyConButtons, String, String) =
            side == .left ? (.l, .zl, "L", "ZL") : (.r, .zr, "R", "ZR")
        return ZStack {
            PadButton(pressed: input.buttons.contains(trigger), shape: shoulderShape(big: 16),
                      width: 68, height: 16) {
                label(triggerName)
            }
            .position(x: mx(40), y: 10)
            PadButton(pressed: input.buttons.contains(bumper), shape: shoulderShape(big: 14),
                      width: 72, height: 16) {
                label(bumperName)
            }
            .position(x: mx(46), y: 30)
        }
    }

    /// A shoulder button: rounded more on the outer end, like the Joy-Con's top corner.
    private func shoulderShape(big: CGFloat) -> UnevenRoundedRectangle {
        side == .left
            ? UnevenRoundedRectangle(topLeadingRadius: big, bottomLeadingRadius: 4,
                                     bottomTrailingRadius: 4, topTrailingRadius: 7,
                                     style: .continuous)
            : UnevenRoundedRectangle(topLeadingRadius: 7, bottomLeadingRadius: 4,
                                     bottomTrailingRadius: 4, topTrailingRadius: big,
                                     style: .continuous)
    }

    private var leftControls: some View {
        ZStack {
            roundButton(.minus, at: CGPoint(x: 80, y: 66), diameter: 16) {
                symbol("minus", size: 8)
            }
            Stick(x: input.stickX, y: input.stickY, pressed: input.buttons.contains(.stick))
                .position(x: 50, y: 122)
            roundButton(.up, at: CGPoint(x: 50, y: 190)) { symbol("arrowtriangle.up.fill") }
            roundButton(.left, at: CGPoint(x: 26, y: 214)) { symbol("arrowtriangle.left.fill") }
            roundButton(.right, at: CGPoint(x: 74, y: 214)) { symbol("arrowtriangle.right.fill") }
            roundButton(.down, at: CGPoint(x: 50, y: 238)) { symbol("arrowtriangle.down.fill") }
            PadButton(pressed: input.buttons.contains(.capture),
                      shape: RoundedRectangle(cornerRadius: 4, style: .continuous),
                      width: 17, height: 17) {
                Circle()
                    .frame(width: 7, height: 7)
            }
            .position(x: 70, y: 280)
        }
    }

    private var rightControls: some View {
        ZStack {
            roundButton(.plus, at: CGPoint(x: 40, y: 66), diameter: 16) {
                symbol("plus", size: 8)
            }
            roundButton(.x, at: CGPoint(x: 70, y: 98)) { label("X") }
            roundButton(.y, at: CGPoint(x: 46, y: 122)) { label("Y") }
            roundButton(.a, at: CGPoint(x: 94, y: 122)) { label("A") }
            roundButton(.b, at: CGPoint(x: 70, y: 146)) { label("B") }
            Stick(x: input.stickX, y: input.stickY, pressed: input.buttons.contains(.stick))
                .position(x: 70, y: 216)
            roundButton(.home, at: CGPoint(x: 50, y: 276), diameter: 19) {
                symbol("house.fill", size: 8)
            }
            roundButton(.c, at: CGPoint(x: 50, y: 304), diameter: 17) { label("C") }
        }
    }

    // MARK: Building blocks

    private func roundButton<Label: View>(_ button: JoyConButtons, at point: CGPoint,
                                          diameter: CGFloat = 22,
                                          @ViewBuilder label: () -> Label) -> some View
    {
        PadButton(pressed: input.buttons.contains(button), shape: Circle(), width: diameter,
                  height: diameter, label: label)
            .position(point)
    }

    private func label(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .bold, design: .rounded))
            .fixedSize()
    }

    private func symbol(_ name: String, size: CGFloat = 9) -> some View {
        Image(systemName: name)
            .font(.system(size: size, weight: .bold))
    }

    // MARK: Accessibility

    private var accessibilityValue: String {
        let names: [(JoyConButtons, String)] = [
            (.zl, "ZL"), (.l, "L"), (.zr, "ZR"), (.r, "R"), (.minus, "Minus"), (.plus, "Plus"),
            (.x, "X"), (.y, "Y"), (.a, "A"), (.b, "B"),
            (.up, "Up"), (.down, "Down"), (.left, "Left"), (.right, "Right"),
            (.stick, "Stick button"), (.capture, "Capture"), (.home, "Home"), (.c, "C"),
            (.sl, "SL"), (.sr, "SR"),
        ]
        let pressed = names.filter { input.buttons.contains($0.0) }.map(\.1)
        let buttons = pressed.isEmpty
            ? "No buttons pressed"
            : pressed.formatted(.list(type: .and)) + " pressed"
        return buttons + ", stick " + stickDirection
    }

    private var stickDirection: String {
        let x = input.stickX, y = input.stickY
        guard x * x + y * y >= 0.2 * 0.2 else { return "centered" }
        // Eight directions, 45° each, counterclockwise from right.
        let names = ["right", "up and right", "up", "up and left",
                     "left", "down and left", "down", "down and right"]
        let angle = atan2(y, x) * 180 / .pi
        let sector = Int(((angle + 360 + 22.5).truncatingRemainder(dividingBy: 360)) / 45)
        return names[sector]
    }
}

/// A button: lit in the accent color while pressed.
private struct PadButton<S: Shape, Label: View>: View {
    let pressed: Bool
    let shape: S
    let width: CGFloat
    let height: CGFloat
    @ViewBuilder let label: Label

    var body: some View {
        shape
            .fill(pressed ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(Color.primary.opacity(0.08)))
            .overlay {
                shape.stroke(pressed ? Color.accentColor : Color.primary.opacity(0.28), lineWidth: 1)
            }
            .overlay {
                label.foregroundStyle(pressed ? Color.white : Color.secondary)
            }
            .frame(width: width, height: height)
            .shadow(color: pressed ? Color.accentColor.opacity(0.6) : .clear, radius: 5)
            .animation(.snappy(duration: 0.12), value: pressed)
    }
}

/// The stick: a fixed well and a cap that moves with the stick, a line from the center showing
/// how far. Pressing the stick in lights the cap.
private struct Stick: View {
    /// -1...1, right and up positive.
    let x: Double
    let y: Double
    let pressed: Bool

    private let wellRadius: CGFloat = 30
    private let capRadius: CGFloat = 18
    /// How far the cap's center moves at full tilt.
    private let travel: CGFloat = 15

    var body: some View {
        let offset = CGSize(width: x * travel, height: -y * travel)
        let moved = x != 0 || y != 0
        ZStack {
            Circle()
                .fill(Color.primary.opacity(0.05))
                .overlay(Circle().stroke(Color.primary.opacity(0.22), lineWidth: 1))
                .frame(width: wellRadius * 2, height: wellRadius * 2)
            // Crosshair at the rest position.
            Path { path in
                path.move(to: CGPoint(x: wellRadius - 5, y: wellRadius))
                path.addLine(to: CGPoint(x: wellRadius + 5, y: wellRadius))
                path.move(to: CGPoint(x: wellRadius, y: wellRadius - 5))
                path.addLine(to: CGPoint(x: wellRadius, y: wellRadius + 5))
            }
            .stroke(Color.primary.opacity(0.25), lineWidth: 1)
            .frame(width: wellRadius * 2, height: wellRadius * 2)
            Circle()
                .fill(pressed ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(Color.primary.opacity(0.16)))
                .overlay {
                    Circle().stroke(moved || pressed ? Color.accentColor : Color.primary.opacity(0.35),
                                    lineWidth: moved ? 2 : 1)
                }
                .frame(width: capRadius * 2, height: capRadius * 2)
                .shadow(color: pressed ? Color.accentColor.opacity(0.6) : .clear, radius: 5)
                .offset(offset)
            // From the rest position to the stick's position, on top of the cap.
            Path { path in
                path.move(to: CGPoint(x: wellRadius, y: wellRadius))
                path.addLine(to: CGPoint(x: wellRadius + offset.width, y: wellRadius + offset.height))
            }
            .stroke(pressed ? Color.white : Color.accentColor,
                    style: StrokeStyle(lineWidth: 2, lineCap: .round))
            .frame(width: wellRadius * 2, height: wellRadius * 2)
            .opacity(moved ? 1 : 0)
            Circle()
                .fill(pressed ? Color.white : Color.accentColor)
                .frame(width: 6, height: 6)
                .offset(offset)
                .opacity(moved ? 1 : 0)
        }
        .frame(width: wellRadius * 2, height: wellRadius * 2)
        .animation(.snappy(duration: 0.12), value: pressed)
    }
}

extension JoyConSide {
    /// Each Joy-Con's own color: neon blue on the left, neon red on the right.
    var color: Color {
        self == .left
            ? Color(red: 0.10, green: 0.72, blue: 0.95)
            : Color(red: 1.00, green: 0.38, blue: 0.40)
    }
}

#Preview("Left and right") {
    HStack(spacing: 40) {
        JoyConDiagram(side: .left, input: JoyConInput(buttons: [.zl, .up, .sl], stickX: 0.6, stickY: 0.5))
        JoyConDiagram(side: .right, input: JoyConInput(buttons: [.a, .r, .home], stickX: -0.4, stickY: -0.7))
    }
    .padding(40)
}
