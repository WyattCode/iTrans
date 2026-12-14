import SwiftUI

/// 只读预览。对话可以继续；独立查句保留当时的原文、译文和语言方向，不改当前会话。
struct HistoryDetailView: View {
    let record: ConversationRecord
    let session: ConversationSession
    let onContinue: () -> Void
    @Environment(\.inRailPane) private var rail

    var body: some View {
        let turns = record.orderedTurns.map(SwiftDataHistoryStore.turn(from:))
        let summary = HistorySummary(record)
        let export = record.exportText(turns: turns)
        VStack(spacing: 0) {
            ScrollView {
                LazyVStack(spacing: 14) {
                    header(summary, source: turns.first?.sourceText)
                    ForEach(turns) { turn in
                        if turn.kind == .lookup {
                            LookupDetailCard(turn: turn, recordID: record.id, session: session)
                        } else {
                            DetailBubble(turn: turn)
                        }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
            }
            .scrollBounceBehavior(.basedOnSize)
            if !rail {
                HStack(spacing: 10) {
                    ShareLink(item: export) {
                        Label("分享", systemImage: "square.and.arrow.up")
                            .frame(maxWidth: .infinity, minHeight: 48)
                            .glass(in: Capsule())
                    }
                    if !summary.isLookup {
                        Button(action: onContinue) {
                            Label("接着聊", systemImage: "arrow.right.circle")
                                .frame(maxWidth: .infinity, minHeight: 48)
                                .primaryGlass(in: Capsule())
                        }
                    }
                }
                .buttonStyle(.plain)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Theme.fg)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .dynamicTypeSize(...DynamicTypeSize.accessibility1)
            }
        }
        .toolbar {
            if rail {
                ToolbarItem(placement: .topBarTrailing) {
                    ShareLink(item: export) { BarLabel("分享", symbol: "square.and.arrow.up") }
                }
                if !summary.isLookup {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button(action: onContinue) { BarLabel("接着聊", symbol: "arrow.right.circle") }
                    }
                }
            }
        }
    }

    private func header(_ summary: HistorySummary, source: String?) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            if record.titleIsCustom || source?.hasPrefix(record.title.trimmingCharacters(in: CharacterSet(charactersIn: "…"))) != true {
                Text(record.title).font(.title3.bold()).foregroundStyle(Theme.fg)
            }
            Text("\(record.updatedAt.appFormatted(date: .abbreviated, time: .shortened)) · \(summary.languages) · \(summary.count) 条")
                .font(Theme.caption)
                .foregroundStyle(Theme.sub)
        }
        .padding(.bottom, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

/// 同一页可能有不同的语言对，不能用当前会话的语言或「我 / 对方」解释这些句子。
private struct LookupDetailCard: View {
    let turn: Turn
    let recordID: UUID
    let session: ConversationSession
    @State private var copied = false
    @State private var retrying = false
    @State private var error: String?
    @State private var recovered: String?

    var body: some View {
        let source = LanguageOption.with(id: turn.fromID)?.nativeName ?? String(localized: "原文")
        let target = LanguageOption.with(id: turn.toID)?.nativeName ?? String(localized: "译文")
        let translation = turn.translatedText ?? recovered
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                MetaLine(text: "\(source) → \(target)", alignment: .leading) { EmptyView() }
                    .font(Theme.caption)
                    .foregroundStyle(Theme.sub)
                Spacer(minLength: 0)
                if let translation {
                    Button {
                        UIPasteboard.general.string = translation
                        copied = true
                    } label: {
                        Image(systemName: copied ? "checkmark" : BarSymbol.copy)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel(copied ? "已复制" : "复制译文")
                    .task(id: copied) {
                        guard copied else { return }
                        try? await Task.sleep(for: .seconds(1.4))
                        if !Task.isCancelled { copied = false }
                    }
                }
            }
            Text(turn.sourceText).font(.body.weight(.semibold)).textSelection(.enabled)
            if let translation {
                Text(translation).foregroundStyle(Theme.sub).textSelection(.enabled)
            } else if retrying {
                ProgressView()
            } else {
                Text(error ?? String(localized: "没有翻译成功")).foregroundStyle(Theme.err).font(Theme.caption)
                Button("重试") { retrying = true }.frame(minHeight: 44)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(Theme.fg)
        .padding(.horizontal, 16)
        .padding(.top, 4)
        .padding(.bottom, 16)
        .background { CardRowBackground().clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous)) }
        .task(id: retrying) {
            guard retrying else { return }
            defer { retrying = false }
            do {
                recovered = try await session.retryHistoryLookup(turn, in: recordID)
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }
}

/// 我的消息主文是原话，对方的是译文，和对话流一致。
private struct DetailBubble: View {
    let turn: Turn
    private var isMe: Bool { turn.speaker == .me }
    private var mainText: String { (isMe ? turn.sourceText : turn.translatedText) ?? turn.sourceText }
    private var subText: String { (isMe ? turn.translatedText : turn.sourceText) ?? "" }

    var body: some View {
        VStack(alignment: isMe ? .trailing : .leading, spacing: 4) {
            VStack(alignment: .leading, spacing: 4) {
                Text(mainText).font(.body.weight(.semibold)).foregroundStyle(Theme.fg)
                if !subText.isEmpty, subText != mainText {
                    Text(subText).font(.subheadline).foregroundStyle(Theme.sub)
                }
                if turn.translatedText == nil {
                    Text("没有翻译成功").font(Theme.caption).foregroundStyle(Theme.err)
                }
            }
            .textSelection(.enabled)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(isMe ? Theme.bubbleMe : Theme.bubbleThem, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .frame(maxWidth: 360, alignment: isMe ? .trailing : .leading)
            MetaLine(text: meta, alignment: isMe ? .trailing : .leading) { EmptyView() }
                .font(Theme.caption).foregroundStyle(Theme.sub).padding(.horizontal, 6)
        }
        .frame(maxWidth: .infinity, alignment: isMe ? .trailing : .leading)
        .accessibilityElement(children: .combine)
    }

    private var meta: String {
        let who = isMe ? String(localized: "我") : String(localized: "对方")
        let time = turn.createdAt.appFormatted(date: .omitted, time: .shortened)
        guard let kind = turn.kind.label else { return "\(who) · \(time)" }
        return "\(who) · \(time) · \(kind)"
    }
}

@MainActor
extension ConversationRecord {
    var exportText: String { exportText(turns: orderedTurns.map(SwiftDataHistoryStore.turn(from:))) }

    fileprivate func exportText(turns: [Turn]) -> String {
        let me = LanguageOption.with(id: meID) ?? .zhHans
        let them = LanguageOption.with(id: themID) ?? .en
        return title + "\n\n" + ConversationSession.transcript(turns: turns, me: me, them: them)
    }
}
