import PDFCore
import SwiftUI

// MARK: Dates

/// Wraps NSDatePicker, which unlike the SwiftUI one shows seconds and honors any time zone.
struct PreciseDatePicker: NSViewRepresentable {
    @Binding var date: Date
    var timeZone: TimeZone

    func makeNSView(context: Context) -> NSDatePicker {
        let p = NSDatePicker()
        p.datePickerStyle = .textField
        p.datePickerElements = [.yearMonthDay, .hourMinuteSecond]
        p.presentsCalendarOverlay = true
        p.isBezeled = false
        p.isBordered = false
        p.drawsBackground = false
        p.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        p.locale = .current
        p.target = context.coordinator
        p.action = #selector(Coordinator.changed(_:))
        p.setContentHuggingPriority(.required, for: .horizontal)
        return p
    }
    func updateNSView(_ p: NSDatePicker, context: Context) {
        context.coordinator.parent = self
        if p.timeZone != timeZone { p.timeZone = timeZone }
        if p.dateValue != date { p.dateValue = date }
    }
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    @MainActor final class Coordinator: NSObject {
        var parent: PreciseDatePicker
        init(_ p: PreciseDatePicker) { parent = p }
        @objc func changed(_ s: NSDatePicker) { parent.date = s.dateValue }
    }
}

struct DateRow: View {
    var title: String
    var subtitle: String?
    @Binding var date: PDFDate?
    /// File system dates carry no time zone of their own.
    var showsZone = true
    var allowsRemoval = true
    var invalidText: String?
    var others: [(String, PDFDate)] = []
    @State private var shifting = false

    static let offsets: [Int] = [
        -720, -660, -600, -570, -540, -480, -420, -360, -300, -240, -210, -180, -120, -60, 0, 60, 120, 180, 210, 240, 270, 300,
        330, 345, 360, 390, 420, 480, 525, 540, 570, 600, 630, 660, 720, 765, 780, 840,
    ]
    static func zoneName(_ m: Int?) -> String {
        guard let m else { return L("No Time Zone") }
        return m == 0
            ? "UTC"
            : String(format: "UTC%@%d", m < 0 ? "−" : "+", abs(m) / 60)
                + (m % 60 == 0 ? "" : String(format: ":%02d", abs(m) % 60))
    }

    var body: some View {
        LabeledContent {
            HStack(spacing: 8) {
                if let d = date {
                    PreciseDatePicker(
                        date: Binding {
                            d.date
                        } set: {
                            date = PDFDate($0, offset: d.offset)
                        }, timeZone: d.timeZone
                    ).fixedSize()
                    if showsZone {
                        Menu(Self.zoneName(d.offset)) {
                            Section("Change Time Zone, Keep Instant") {
                                Button("This Mac’s Time Zone") { date = .local(d.date) }
                                Button("UTC") { date = PDFDate(d.date, offset: 0) }
                                Menu("Other") {
                                    ForEach(Self.offsets, id: \.self) { o in
                                        Button(Self.zoneName(o)) { date = PDFDate(d.date, offset: o) }
                                    }
                                }
                            }
                            Section("Change Time Zone, Keep Clock Time") {
                                Menu("Set") {
                                    ForEach(Self.offsets, id: \.self) { o in
                                        Button(Self.zoneName(o)) {
                                            date = PDFDate(
                                                d.date.addingTimeInterval(
                                                    Double(d.timeZone.secondsFromGMT(for: d.date) - o * 60)), offset: o)
                                        }
                                    }
                                }
                                Button("No Time Zone") { date = PDFDate(d.date, offset: nil) }
                            }
                        }
                        .menuStyle(.borderlessButton).fixedSize().foregroundStyle(.secondary).font(.callout)
                    }
                } else {
                    Text(invalidText.map { "Invalid: \($0)" } ?? "None").foregroundStyle(
                        invalidText == nil ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.orange))
                }
                Menu {
                    Button("Now", systemImage: "clock") { date = .now() }
                    if !others.isEmpty {
                        Menu("Copy From", systemImage: "doc.on.doc") {
                            ForEach(others, id: \.0) { o in Button(o.0) { date = o.1 } }
                        }
                    }
                    if date != nil {
                        Button("Shift By…", systemImage: "arrow.left.and.right") { shifting = true }
                        if allowsRemoval {
                            Divider()
                            Button("Remove", systemImage: "trash", role: .destructive) { date = nil }
                        }
                    }
                } label: {
                    Image(systemName: date == nil ? "plus.circle" : "ellipsis.circle")
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .popover(isPresented: $shifting) {
                    ShiftPopover { n in
                        date = date.map { PDFDate($0.date.addingTimeInterval(n), offset: $0.offset) }
                        shifting = false
                    }
                }
            }
        } label: {
            Text(title)
            Text([date?.date.formatted(.relative(presentation: .named)), subtitle].compactMap { $0 }.joined(separator: " · "))
        }
    }
}

struct ShiftPopover: View {
    var apply: (TimeInterval) -> Void
    @State private var amount = 1
    @State private var unit = 86400.0
    var body: some View {
        HStack {
            TextField("Amount", value: $amount, format: .number).labelsHidden().frame(width: 60)
            Stepper("", value: $amount).labelsHidden()
            Picker("", selection: $unit) {
                Text("seconds").tag(1.0)
                Text("minutes").tag(60.0)
                Text("hours").tag(3600.0)
                Text("days").tag(86400.0)
                Text("weeks").tag(604800.0)
            }.labelsHidden().fixedSize()
            Button("Shift") { apply(Double(amount) * unit) }.buttonStyle(.glassProminent).keyboardShortcut(.defaultAction)
        }
        .padding()
    }
}

// MARK: Code editing

struct CodeEditor: NSViewRepresentable {
    @Binding var text: String
    var editable = true
    var wraps = false

    func makeNSView(context: Context) -> NSScrollView {
        let s = NSTextView.scrollableTextView()
        let t = s.documentView as! NSTextView
        t.isRichText = false
        t.allowsUndo = true
        t.isEditable = editable
        t.isAutomaticQuoteSubstitutionEnabled = false
        t.isAutomaticDashSubstitutionEnabled = false
        t.isAutomaticTextReplacementEnabled = false
        t.isAutomaticSpellingCorrectionEnabled = false
        t.isContinuousSpellCheckingEnabled = false
        t.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        t.textContainerInset = NSSize(width: 10, height: 10)
        t.drawsBackground = false
        s.drawsBackground = false
        t.usesFindBar = true
        t.isIncrementalSearchingEnabled = true
        if !wraps {
            s.hasHorizontalScroller = true
            t.isHorizontallyResizable = true
            t.textContainer?.widthTracksTextView = false
            t.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
            t.textContainer?.size = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        }
        t.delegate = context.coordinator
        t.string = text
        return s
    }
    func updateNSView(_ s: NSScrollView, context: Context) {
        context.coordinator.parent = self
        let t = s.documentView as! NSTextView
        t.isEditable = editable
        if t.string != text {
            t.string = text
            t.scrollToBeginningOfDocument(nil)
        }
    }
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    @MainActor final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: CodeEditor
        init(_ p: CodeEditor) { parent = p }
        func textDidChange(_ n: Notification) { parent.text = (n.object as! NSTextView).string }
    }
}

// MARK: Chips and layout

struct FlowLayout: Layout {
    var spacing: CGFloat = 6
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(proposal.width ?? 400, subviews).size
    }
    func placeSubviews(in b: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (v, p) in zip(subviews, arrange(b.width, subviews).points) {
            v.place(at: CGPoint(x: b.minX + p.x, y: b.minY + p.y), proposal: .unspecified)
        }
    }
    private func arrange(_ width: CGFloat, _ subs: Subviews) -> (points: [CGPoint], size: CGSize) {
        var pts: [CGPoint] = []
        var x: CGFloat = 0
        var y: CGFloat = 0
        var row: CGFloat = 0
        var maxX: CGFloat = 0
        for s in subs {
            let z = s.sizeThatFits(.unspecified)
            if x > 0, x + z.width > width {
                x = 0
                y += row + spacing
                row = 0
            }
            pts.append(CGPoint(x: x, y: y))
            x += z.width + spacing
            row = max(row, z.height)
            maxX = max(maxX, x - spacing)
        }
        return (pts, CGSize(width: min(width, maxX), height: y + row))
    }
}

struct TokenField: View {
    var placeholder: String
    @Binding var tokens: [String]
    @State private var draft = ""
    @FocusState private var focused: Bool

    var body: some View {
        FlowLayout {
            ForEach(Array(tokens.enumerated()), id: \.offset) { i, t in
                HStack(spacing: 4) {
                    Text(t).lineLimit(1)
                    Button("Remove \(t)", systemImage: "xmark") { withAnimation(.snappy) { _ = tokens.remove(at: i) } }
                        .labelStyle(.iconOnly).buttonStyle(.plain).font(.caption2.bold()).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 9).padding(.vertical, 4)
                .background(.tint.opacity(0.13), in: .capsule)
            }
            TextField(placeholder, text: $draft, prompt: Text(placeholder))
                .labelsHidden().textFieldStyle(.plain).frame(width: 150).padding(.vertical, 4).focused($focused)
                .onSubmit {
                    add()
                    focused = true
                }
                .onChange(of: draft) { if draft.contains(where: { ",;".contains($0) }) { add() } }
                .onChange(of: focused) { if !focused { add() } }
        }
    }
    private func add() {
        let new = draft.split(whereSeparator: { ",;".contains($0) }).map { $0.trimmingCharacters(in: .whitespaces) }.filter {
            !$0.isEmpty && !tokens.contains($0)
        }
        draft = ""
        if !new.isEmpty { withAnimation(.snappy) { tokens += new } }
    }
}

struct Chip: View {
    var text: String, icon: String
    var tint: Color = .secondary
    var body: some View {
        Label(text, systemImage: icon).font(.callout.weight(.medium)).foregroundStyle(
            tint == .secondary ? AnyShapeStyle(.secondary) : AnyShapeStyle(tint)
        )
        .padding(.horizontal, 10).padding(.vertical, 5).background(tint.opacity(0.13), in: .capsule)
    }
}

struct CopyableValue: View {
    var value: String
    var mono = true
    @State private var copied = false
    var body: some View {
        HStack(spacing: 6) {
            Text(value).font(mono ? .callout.monospaced() : .body).textSelection(.enabled).lineLimit(2).truncationMode(.middle)
                .multilineTextAlignment(.trailing)
            Button("Copy", systemImage: copied ? "checkmark" : "doc.on.doc") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(value, forType: .string)
                withAnimation { copied = true }
                Task {
                    try? await Task.sleep(for: .seconds(1.2))
                    withAnimation { copied = false }
                }
            }
            .labelStyle(.iconOnly).buttonStyle(.borderless).contentTransition(.symbolEffect(.replace)).foregroundStyle(.secondary)
        }
    }
}

extension View {
    /// Grouped form that keeps a comfortable reading width in large windows.
    func paneForm() -> some View {
        formStyle(.grouped).scrollContentBackground(.hidden).frame(maxWidth: 860).frame(maxWidth: .infinity)
    }
}

extension Int { var bytes: String { Int64(self).formatted(.byteCount(style: .file)) } }
