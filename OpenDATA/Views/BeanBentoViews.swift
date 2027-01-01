import SwiftUI
import OpenDATACore

/// 5×7 纯圆点阵数字绘制（不依赖外部字体文件，呈现 OpenHOYI DATA BAR Bento 电子屏质感）。
struct DottedMatrixText: View {
    var text: String
    var color: Color = Color(hex: 0x1E293B)
    var dotDiameter: CGFloat = 4.0

    private static let glyphs: [Character: [String]] = [
        "0": ["01110", "10001", "10011", "10101", "11001", "10001", "01110"],
        "1": ["00100", "01100", "00100", "00100", "00100", "00100", "01110"],
        "2": ["01110", "10001", "00001", "00010", "00100", "01000", "11111"],
        "3": ["11110", "00001", "00001", "01110", "00001", "00001", "11110"],
        "4": ["00010", "00110", "01010", "10010", "11111", "00010", "00010"],
        "5": ["11111", "10000", "11110", "00001", "00001", "10001", "01110"],
        "6": ["00110", "01000", "10000", "11110", "10001", "10001", "01110"],
        "7": ["11111", "00001", "00010", "00100", "01000", "01000", "01000"],
        "8": ["01110", "10001", "10001", "01110", "10001", "10001", "01110"],
        "9": ["01110", "10001", "10001", "01111", "00001", "00010", "01100"],
        "<": ["00010", "00100", "01000", "10000", "01000", "00100", "00010"],
        "-": ["00000", "00000", "00000", "11111", "00000", "00000", "00000"]
    ]

    var body: some View {
        let chars = Array(text)
        let colCount = max(1, chars.count * 6 - 1)
        let w = CGFloat(colCount) * dotDiameter * 1.6
        let h = CGFloat(7) * dotDiameter * 1.6
        Canvas { ctx, _ in
            for (ci, ch) in chars.enumerated() {
                guard let rows = Self.glyphs[ch] else { continue }
                for (r, rowStr) in rows.enumerated() {
                    let bits = Array(rowStr)
                    for (c, bit) in bits.enumerated() where bit == "1" {
                        let gx = CGFloat(ci * 6 + c) * dotDiameter * 1.6
                        let gy = CGFloat(r) * dotDiameter * 1.6
                        ctx.fill(Path(ellipseIn: CGRect(x: gx, y: gy, width: dotDiameter, height: dotDiameter)), with: .color(color))
                    }
                }
            }
        }
        .frame(width: w, height: h)
        .accessibilityLabel(text)
    }
}

/// OpenHOYI #374 Bento 双点阵杯数预估卡（剩余杯数 + 整袋总杯数，4 级粉量基准）。
struct BeanCupEstimateBentoCard: View {
    var estimate: BeanCupEstimate
    var batchName: String
    var accentColor: Color
    var scheme: ColorScheme
    var remainingGrams: Double = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("杯数预估 · \(batchName)", systemImage: "cup.and.saucer")
                    .font(.caption.weight(.semibold)).foregroundStyle(accentColor)
                Spacer()
                Text(estimate.canBrewAtLeastOneCup ? "余量充足" : "不足 1 杯 · 建议补豆")
                    .font(.caption2).foregroundStyle(Theme.muted)
            }
            HStack(alignment: .center, spacing: 20) {
                VStack(alignment: .leading, spacing: 6) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color(hex: 0x0F172A).opacity(scheme == .dark ? 0.55 : 0.06))
                        DottedMatrixText(text: estimate.formattedRemainingCups,
                                         color: estimate.canBrewAtLeastOneCup ? accentColor : Theme.dangerRed,
                                         dotDiameter: estimate.formattedRemainingCups.count > 1 ? 3.4 : 4.6)
                            .padding(.vertical, 10).padding(.horizontal, 14)
                    }
                    Text("剩余可冲（杯）").font(.caption2).foregroundStyle(Theme.muted)
                }
                VStack(alignment: .leading, spacing: 6) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color(hex: 0x0F172A).opacity(scheme == .dark ? 0.55 : 0.06))
                        DottedMatrixText(text: estimate.formattedTotalCups, color: Theme.muted, dotDiameter: 2.8)
                            .padding(.vertical, 8).padding(.horizontal, 10)
                    }
                    Text("整袋总杯数").font(.caption2).foregroundStyle(Theme.muted)
                }
                Spacer()
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Theme.muted.opacity(0.18)).frame(height: 5)
                    Capsule().fill(accentColor).frame(width: max(4, geo.size.width * estimate.remainingRatio), height: 5)
                }
            }.frame(height: 5)
            Text(estimate.footerText).font(.caption2).foregroundStyle(Theme.muted)
            HStack(spacing: 10) {
                dualStandardCupsBox(title: "意式 18g / 杯", cups: max(0, Int(floor(max(0, remainingGrams) / 18.0 + 1e-6))))
                dualStandardCupsBox(title: "手冲 15g / 杯", cups: max(0, Int(floor(max(0, remainingGrams) / 15.0 + 1e-6))))
            }
        }
        .padding(14)
        .background(Color(hex: 0xF8FAFC).opacity(scheme == .dark ? 0.06 : 1.0))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(accentColor.opacity(0.16), lineWidth: 1))
    }

    private func dualStandardCupsBox(title: String, cups: Int) -> some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.caption2.weight(.semibold)).foregroundStyle(Theme.muted)
                Text("标准粉量估算").font(.system(size: 10)).foregroundStyle(Theme.muted.opacity(0.85))
            }
            Spacer(minLength: 2)
            Text("\(cups)")
                .font(.system(size: 20, weight: .bold, design: .rounded).monospacedDigit())
                .foregroundStyle(accentColor)
            Text("杯").font(.caption2).foregroundStyle(Theme.muted)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity)
        .background(accentColor.opacity(0.07))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

/// OpenHOYI #360 调参笔记卡：只在有研磨笔记或下杯建议时出现，绝不渲染「0」「—」占位。
struct BeanDialInNoteCard: View {
    var note: BeanDialInNote
    var accentColor: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("本杯调参笔记", systemImage: "slider.horizontal.3").font(.subheadline.bold()).foregroundStyle(accentColor)
            Text(note.summaryLine).font(.caption.monospacedDigit())
            if !note.grindLine.isEmpty {
                Text(note.grindLine).font(.caption).fixedSize(horizontal: false, vertical: true)
            }
            if !note.nextLine.isEmpty {
                Text(note.nextLine).font(.caption).foregroundStyle(accentColor).fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(accentColor.opacity(0.06))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}
