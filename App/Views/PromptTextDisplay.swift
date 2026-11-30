//
//  PromptTextDisplay.swift
//  提词文字显示（全屏与 PiP 复用）
//

import SwiftUI

struct PromptTextDisplay: View {
    @ObservedObject var viewModel: PromptViewModel
    let settings: AppSettings
    let fontSize: CGFloat

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .top) {
                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: false) {
                        VStack(spacing: 10 * settings.spacing.multiplier) {
                            // 顶部留白，让当前行停在参考线处
                            Color.clear.frame(height: geo.size.height * settings.guidePosition)
                            ForEach(Array(viewModel.lines.enumerated()), id: \.offset) { idx, line in
                                Text(line)
                                    .font(.system(size: fontSize, weight: .semibold))
                                    .multilineTextAlignment(settings.align.alignment)
                                    .foregroundColor(textColor(for: idx))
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
            }
            .mirror(settings.mirror)
            .background(settings.scheme.background)
        }
    }

    private var frameAlignment: Alignment {
        switch settings.align {
        case .leading: return .leading
        case .center: return .center
        case .trailing: return .trailing
        }
    }

    private func textColor(for idx: Int) -> Color {
        let base = settings.scheme.textColor
        if idx < viewModel.currentLine { return base.opacity(0.35) }
        return base
    }

    @ViewBuilder
    private func highlight(for idx: Int) -> some View {
        if idx == viewModel.currentLine && (settings.guide == .highlight || settings.guide == .both) {
            RoundedRectangle(cornerRadius: 8).fill(settings.scheme.highlightColor)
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
                        .fill(settings.scheme.accent)
                        .frame(width: 14, height: 10)
                    Spacer()
                }
                Spacer()
            }
            .allowsHitTesting(false)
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
