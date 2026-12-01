//
//  PromptTextDisplay.swift
//  提词文字显示（全屏与 PiP 复用）
//  - 过去行整行变灰；当前行已读字符逐字变灰，未读保持原色。
//  - 开拍倒计时：顶部「双击可暂停提词」胶囊 + 居中大圈数字，倒计时结束后消失。
//  - 小窗双击切换播放 / 暂停。
//

import SwiftUI

struct PromptTextDisplay: View {
    @ObservedObject var viewModel: PromptViewModel
    @ObservedObject var session: PromptSession
    let settings: AppSettings
    let fontSize: CGFloat

    private var scheme: PromptScheme { settings.scheme }

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .top) {
                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: false) {
                        VStack(spacing: 10 * settings.spacing.multiplier) {
                            // 顶部留白，让当前行停在参考线处
                            Color.clear.frame(height: geo.size.height * settings.guidePosition)
                            ForEach(Array(viewModel.lines.enumerated()), id: \.offset) { idx, line in
                                Text(lineAttributed(line, idx: idx))
                                    .font(.system(size: fontSize, weight: .semibold))
                                    .multilineTextAlignment(settings.align.alignment)
                                    .frame(maxWidth: .infinity, alignment: frameAlignment)
                                    .padding(.horizontal, 16)
                                    .id(idx)
                                    .background(highlight(for: idx))
                            }
                            Color.clear.frame(height: geo.size.height * (1 - settings.guidePosition))
                        }
                    }
                    .onChange(of: viewModel.currentLine) { line in
                        withAnimation(.easeInOut(duration: 0.2)) {
                            proxy.scrollTo(line, anchor: .center)
                        }
                    }
                }

                guideOverlay(in: geo.size)
                countdownOverlay
            }
            .mirror(settings.mirror)
            .background(scheme.background)
            .contentShape(Rectangle())
            .onTapGesture(count: 2) { viewModel.toggle() }
        }
    }

    private var frameAlignment: Alignment {
        switch settings.align {
        case .leading: return .leading
        case .center: return .center
        case .trailing: return .trailing
        }
    }

    // MARK: - 逐字着色

    private func lineAttributed(_ line: String, idx: Int) -> AttributedString {
        let base = scheme.textColor
        let gray = base.opacity(0.35)

        if idx < viewModel.currentLine {
            var a = AttributedString(line)
            a.foregroundColor = gray
            return a
        }
        if idx > viewModel.currentLine {
            return AttributedString(line)
        }

        // 当前行：按已读到的非空白字符逐字变灰
        let read = viewModel.currentLineReadCount
        var result = AttributedString()
        var seen = 0
        for ch in line {
            var a = AttributedString(String(ch))
            if !ch.isSpokenChar {
                // 标点 / 空白：不参与变灰计数；落在已读区内时也一起变灰，
                // 避免「说完的一句话里标点还亮着」的割裂感。
                a.foregroundColor = seen < read ? gray : base
            } else if seen < read {
                a.foregroundColor = gray
                seen += 1
            } else {
                a.foregroundColor = base
                seen += 1
            }
            result.append(a)
        }
        return result
    }

    @ViewBuilder
    private func highlight(for idx: Int) -> some View {
        if idx == viewModel.currentLine && (settings.guide == .highlight || settings.guide == .both) {
            RoundedRectangle(cornerRadius: 8).fill(scheme.highlightColor)
        } else {
            Color.clear
        }
    }

    @ViewBuilder
    private func guideOverlay(in size: CGSize) -> some View {
        if settings.guide == .triangle || settings.guide == .both {
            VStack {
                Spacer()
                    .frame(height: size.height * settings.guidePosition)
                HStack {
                    Triangle()
                        .fill(scheme.accent)
                        .frame(width: 14, height: 10)
                    Spacer()
                }
                Spacer()
            }
            .allowsHitTesting(false)
        }
    }

    // MARK: - 顶部状态胶囊 + 开拍倒计时大圈

    @ViewBuilder
    private var countdownOverlay: some View {
        ZStack {
            VStack(spacing: 16) {
                statusCapsule
                Spacer()
                if let left = session.countdownLeft {
                    Circle()
                        .fill(Color.blue)
                        .frame(width: 88, height: 88)
                        .overlay(
                            Text("\(left)")
                                .font(.system(size: 40, weight: .bold))
                                .foregroundColor(.white)
                        )
                }
                Spacer()
            }
        }
        .allowsHitTesting(false)
    }

    private var statusCapsuleText: String? {
        // 语音识别状态优先显示：以前只显示倒计时/暂停提示，
        // 识别完全没工作时用户看不到任何反馈，只能以为「它听不着我」。
        if let line = session.speechStatusLine { return line }
        if session.countdownLeft != nil { return "双击可暂停提词" }
        if !viewModel.playing { return "双击恢复提示词" }
        return nil
    }

    private var statusIsAlert: Bool {
        guard let line = session.speechStatusLine else { return false }
        return line.hasPrefix("语音异常") || line.hasPrefix("语音不可用")
    }

    @ViewBuilder
    private var statusCapsule: some View {
        if let text = statusCapsuleText {
            Text(text)
                .font(.caption)
                .foregroundColor(.white)
                .lineLimit(2)
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .background(Capsule().fill(statusIsAlert ? Color.red : Color.blue))
                .padding(.top, 12)
        }
    }
}

/// 朝上的小三角
struct Triangle: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: rect.midX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        p.closeSubpath()
        return p
    }
}

extension View {
    @ViewBuilder
    func mirror(_ mirror: Mirror) -> some View {
        switch mirror {
        case .off: self
        case .horizontal: self.scaleEffect(x: -1, y: 1)
        case .vertical: self.scaleEffect(x: 1, y: -1)
        case .both: self.scaleEffect(x: -1, y: -1)
        }
    }
}
