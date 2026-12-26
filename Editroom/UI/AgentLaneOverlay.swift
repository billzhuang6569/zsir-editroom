import SwiftUI

struct AgentLaneHeader: View {
    let close: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "sparkles")
                .font(.system(size: 11, weight: .semibold))
                .accessibilityHidden(true)
            Text("Agent")
                .font(.system(size: 11, weight: .semibold))
                .fixedSize()
            Spacer(minLength: 0)
            Button(action: close) {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(Theme.textDim)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(ui("隐藏 Agent 标注", "Hide Agent annotations"))
            .help(ui("隐藏 Agent 标注", "Hide Agent annotations"))
        }
        .foregroundStyle(Theme.accentLabel)
        .padding(.leading, 12)
        .padding(.trailing, 6)
        .background {
            Theme.bg.overlay(Theme.accent.opacity(0.04))
        }
        .overlay(Hairline(), alignment: .bottom)
    }
}

struct AgentLaneOverlay: View {
    let lane: AgentLane
    @ObservedObject var view: TimelineViewState
    let fps: Double
    @Binding var detailsVisible: Bool
    let locate: (Int) -> Void

    private struct DetailSelection: Equatable {
        let anchor: Int
        let ids: [Int]
    }
    @State private var hovered: DetailSelection?
    @State private var shown: DetailSelection?
    @State private var reading = false
    @FocusState private var focused: Int?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            let marks = AgentLaneGeometry(width: width, pointsPerSecond: view.pps, scrollX: view.scrollX, fps: fps)
                .marks(for: lane.items)
            ZStack(alignment: .topLeading) {
                ForEach(marks) { mark in
                    annotation(mark, among: marks, width: width)
                        .zIndex(mark.kind == .marker ? 1 : 0)
                }
            }
            .frame(width: width, height: TimelineLayout.agentRow, alignment: .topLeading)
            .onChange(of: focused) { _, id in
                reading = false
                if let mark = marks.first(where: { $0.id == id }) {
                    shown = selection(mark, at: center(mark.hit), among: marks)
                } else {
                    shown = hovered
                }
            }
            .overlay(alignment: .topLeading) {
                if let shown, let mark = marks.first(where: { $0.id == shown.anchor }), width >= 100 {
                    detail(shown, mark: mark, width: width)
                }
            }
        }
        .frame(height: TimelineLayout.agentRow)
        .task(id: hovered) {
            let selection = hovered
            if !reduceMotion {
                try? await Task.sleep(for: .milliseconds(selection == nil ? 70 : 90))
            }
            guard !Task.isCancelled else { return }
            if let selection {
                shown = selection
            } else if !reading && focused == nil {
                shown = nil
            }
        }
        .onChange(of: lane) { _, _ in
            focused = nil
            dismissDetails()
        }
        .onChange(of: view.scrollX) { _, _ in if focused == nil { dismissDetails() } }
        .onChange(of: view.pps) { _, _ in if focused == nil { dismissDetails() } }
        .onChange(of: shown != nil) { _, visible in detailsVisible = visible }
        .onChange(of: detailsVisible) { _, visible in if !visible { dismissDetails() } }
        .onExitCommand(perform: dismissDetails)
    }

    private func annotation(_ mark: AgentLaneGeometry.Mark, among marks: [AgentLaneGeometry.Mark], width: CGFloat) -> some View {
        let item = lane.items[mark.id]
        let hot = shown?.anchor == mark.id || focused == mark.id
        let hitWidth = mark.hit.upperBound - mark.hit.lowerBound
        return Button { locate(item.frame) } label: {
            ZStack(alignment: .topLeading) {
                if mark.kind == .range {
                    rangeBlock(mark, item: item, hot: hot)
                } else {
                    marker(mark, item: item, hot: hot, among: marks, width: width)
                }
            }
            .frame(width: hitWidth, height: TimelineLayout.agentRow, alignment: .topLeading)
            .overlay {
                if focused == mark.id {
                    RoundedRectangle(cornerRadius: 5)
                        .strokeBorder(Color(nsColor: Theme.NS.focus), lineWidth: 2)
                        .padding(.vertical, 2)
                        .allowsHitTesting(false)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focused($focused, equals: mark.id)
        .accessibilityLabel(item.label)
        .accessibilityValue(timestamp(item))
        .accessibilityHint(item.detail ?? ui("定位到此处", "Go to this position"))
        .onContinuousHover { phase in
            switch phase {
            case .active(let point):
                hovered = selection(mark, at: mark.hit.lowerBound + point.x, among: marks)
            case .ended:
                if hovered?.anchor == mark.id { hovered = nil }
            }
        }
        .position(x: center(mark.hit), y: TimelineLayout.agentRow / 2)
    }

    private func rangeBlock(_ mark: AgentLaneGeometry.Mark, item: AgentLane.Item, hot: Bool) -> some View {
        let width = mark.band.upperBound - mark.band.lowerBound
        let shape = RoundedRectangle(cornerRadius: 4, style: .continuous)
        return ZStack(alignment: .leading) {
            shape.fill(Theme.accent.opacity(hot ? 0.34 : 0.18))
            shape.strokeBorder(Theme.accent.opacity(hot ? 0.88 : 0.50), lineWidth: 1)
            if width >= 27 {
                Text(verbatim: width >= 54 ? item.label : String(format: "%02d", mark.id + 1))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Theme.text)
                    .lineLimit(1)
                    .padding(.horizontal, 6)
            }
        }
        .frame(width: width, height: TimelineLayout.agentRow - 6, alignment: .leading)
        .offset(x: mark.band.lowerBound - mark.hit.lowerBound, y: 3)
    }

    private func marker(_ mark: AgentLaneGeometry.Mark, item: AgentLane.Item, hot: Bool,
                        among marks: [AgentLaneGeometry.Mark], width: CGFloat) -> some View {
        let x = mark.anchor - mark.hit.lowerBound
        let next = marks.lazy.filter { $0.id != mark.id && $0.anchor > mark.anchor }.map(\.anchor).min() ?? width
        let labelWidth = min(140, next - mark.anchor - 13)
        let color = hot ? Theme.text : Theme.accentLabel
        return ZStack(alignment: .topLeading) {
            Rectangle().fill(Theme.accent.opacity(0.78))
                .frame(width: 1, height: TimelineLayout.agentRow - 8)
                .offset(x: x - 0.5, y: 4)
            RoundedRectangle(cornerRadius: 1.5)
                .fill(color)
                .overlay(RoundedRectangle(cornerRadius: 1.5).strokeBorder(Theme.bg, lineWidth: 1))
                .frame(width: 10, height: 10)
                .rotationEffect(.degrees(45))
                .offset(x: x - 5, y: TimelineLayout.agentRow / 2 - 5)
            if labelWidth >= 40 {
                Text(verbatim: item.label)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(color)
                    .lineLimit(1)
                    .frame(width: labelWidth, height: TimelineLayout.agentRow, alignment: .leading)
                    .offset(x: x + 11)
                    .allowsHitTesting(false)
            }
        }
    }

    private func detail(_ selection: DetailSelection, mark: AgentLaneGeometry.Mark, width: CGFloat) -> some View {
        let cardWidth = min(308, width - 12)
        let anchor = mark.kind == .marker ? mark.anchor : center(mark.band)
        let left = max(6, min(width - cardWidth - 6, anchor - cardWidth / 2))
        let card = RoundedRectangle(cornerRadius: 14, style: .continuous)
        let height = detailHeight(selection, width: cardWidth)
        let limit: CGFloat = 204
        let contents = VStack(alignment: .leading, spacing: 12) {
            ForEach(selection.ids, id: \.self) { id in
                if id != selection.anchor { Hairline() }
                detailItem(lane.items[id], locateItem: selection.ids.count > 1)
            }
        }
        .padding(13)
        return Group {
            if height > limit {
                ScrollView { contents }
            } else {
                contents
            }
        }
        .frame(width: cardWidth, height: min(height, limit), alignment: .topLeading)
        .background(Theme.raised, in: card)
        .overlay(card.strokeBorder(Theme.stroke, lineWidth: 1))
        .clipShape(card)
        .shadow(color: .black.opacity(0.24), radius: 10, y: 4)
        .onHover { inside in
            reading = inside
            if !inside, hovered == nil, focused == nil { shown = nil }
        }
        .offset(x: left, y: 2 - min(height, limit))
    }

    private func detailItem(_ item: AgentLane.Item, locateItem: Bool) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Image(systemName: item.kind == .marker ? "diamond.fill" : "rectangle")
                    .font(.system(size: 9, weight: .semibold))
                    .accessibilityHidden(true)
                Text(verbatim: timestamp(item))
                    .font(Theme.mono(10, .regular))
            }
            .foregroundStyle(Theme.textDim)
            Text(verbatim: item.label)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Theme.text)
                .fixedSize(horizontal: false, vertical: true)
            if let detail = item.detail {
                Text(verbatim: detail)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.textDim)
                    .lineSpacing(4)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if locateItem {
                Button(ui("定位", "Locate")) { locate(item.frame) }
                    .buttonStyle(.plain)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Theme.accentLabel)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func detailHeight(_ selection: DetailSelection, width: CGFloat) -> CGFloat {
        // The card stays compact for a single item and scrolls when many annotations coincide.
        let textWidth = width - 26
        func height(_ text: String, font: NSFont) -> CGFloat {
            (text as NSString).boundingRect(with: CGSize(width: textWidth, height: .greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: font]).height.rounded(.up)
        }
        let content = selection.ids.reduce(CGFloat(0)) { sum, id in
            let item = lane.items[id]
            let title = height(item.label, font: .systemFont(ofSize: 14, weight: .semibold))
            let detailPadding = item.detail.map {
                let body = height($0, font: .systemFont(ofSize: 12))
                return body + 7 + 4 * max(0, (body / 14).rounded(.down) - 1)
            } ?? 0
            return sum + 20 + title + detailPadding + (selection.ids.count > 1 ? 25 : 0)
        }
        return content + CGFloat(selection.ids.count - 1) * 17 + 29
    }

    private func timestamp(_ item: AgentLane.Item) -> String {
        func time(_ frame: Int) -> String { Timecode.string(Double(frame) / fps, fps: fps) }
        if let end = item.endFrame { return time(item.frame) + " – " + time(end) }
        return time(item.frame)
    }

    private func selection(_ mark: AgentLaneGeometry.Mark, at x: CGFloat, among marks: [AgentLaneGeometry.Mark]) -> DetailSelection {
        DetailSelection(anchor: mark.id, ids: AgentLaneGeometry.details(at: x, selected: mark, among: marks).map(\.id))
    }

    private func center(_ bounds: ClosedRange<CGFloat>) -> CGFloat { (bounds.lowerBound + bounds.upperBound) / 2 }

    private func dismissDetails() {
        hovered = nil
        shown = nil
        reading = false
    }
}
