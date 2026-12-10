// Offline measurement of the dashboard drawing workload. Compile with swiftc -O.
import CoreGraphics
import CoreText
import Darwin
import Foundation

func millisecondsOfCPU() -> Double {
    var usage = rusage()
    precondition(getrusage(RUSAGE_SELF, &usage) == 0)
    return Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) * 1000
        + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1000
}

func footprintMiB() -> Double {
    var usage = rusage_info_v4()
    let result = withUnsafeMutablePointer(to: &usage) { pointer in
        pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
            proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0)
        }
    }
    precondition(result == 0)
    return Double(usage.ri_phys_footprint) / 1_048_576
}

func drawSeries(in context: CGContext, samples: [CGFloat], offset: Int, series: Int, plot: Int, gradient: CGGradient) {
    let hasArea = (plot == 0 && series == 0) || (plot == 2 && series >= 2)
    let dashed = (plot == 0 && series == 2) || (plot == 1 && series >= 2) || (plot == 2 && series < 2)
    context.setStrokeColor(red: 0.2 + 0.15 * CGFloat(series), green: 0.4, blue: 0.7, alpha: 1)
    context.setLineWidth(1.5)
    context.setLineDash(phase: 0, lengths: dashed ? [4, 3] : [])
    let middle = samples.count / 2
    for segment in [0..<middle, (middle + 1)..<samples.count] {
        let path = CGMutablePath()
        var firstX: CGFloat = 0
        var lastX: CGFloat = 0
        for i in segment {
            let x = CGFloat(i) * 515 / CGFloat(samples.count - 1)
            let value = samples[(i + offset + series * 17) % samples.count]
            if plot == 3 {
                let level = (value * 10).rounded()
                context.setFillColor(red: level > 5 ? 0.1 : 0.8, green: 0.5, blue: 0.5, alpha: 1)
                context.fillEllipse(in: CGRect(x: x - 2, y: level * 24 - 2, width: 4, height: 4))
                continue
            }
            let point = CGPoint(x: x, y: 36 + value * 110 + CGFloat(series * 23))
            if i == segment.lowerBound {
                firstX = x
                path.move(to: point)
            } else {
                path.addLine(to: point)
            }
            lastX = x
        }
        guard plot != 3 else { continue }
        if hasArea, let area = path.mutableCopy() {
            area.addLine(to: CGPoint(x: lastX, y: 0))
            area.addLine(to: CGPoint(x: firstX, y: 0))
            area.closeSubpath()
            context.saveGState()
            context.addPath(area)
            context.clip()
            context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 0, y: 256), options: [])
            context.restoreGState()
        }
        context.addPath(path)
        context.strokePath()
    }
}

func drawDashboard(in context: CGContext, samples: [CGFloat], offset: Int, ticks: [CTLine], gradient: CGGradient) {
    context.setFillColor(gray: 1, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: 1160, height: 760))
    context.setFillColor(gray: 0.2, alpha: 1)
    let seriesPerPlot = [3, 4, 4, 1]
    for (plot, seriesCount) in seriesPerPlot.enumerated() {
        context.saveGState()
        context.translateBy(x: CGFloat(plot % 2) * 570 + 44, y: CGFloat(plot / 2) * 370 + 28)
        for (index, tick) in ticks.enumerated() {
            let y = CGFloat(index * 64)
            context.setStrokeColor(gray: 0.85, alpha: 1)
            context.setLineWidth(0.5)
            context.strokeLineSegments(between: [.init(x: 0, y: y), .init(x: 515, y: y)])
            context.textPosition = CGPoint(x: -31, y: y)
            CTLineDraw(tick, context)
        }
        for series in 0..<seriesCount {
            drawSeries(in: context, samples: samples, offset: offset, series: series, plot: plot, gradient: gradient)
        }
        context.restoreGState()
    }
    context.flush()
}

let args = CommandLine.arguments
guard args.count == 3, let scale = Int(args[1]), [1, 2].contains(scale),
      let pointCount = Int(args[2]), [180, 1800].contains(pointCount) else {
    FileHandle.standardError.write(Data("Usage: benchmark-dashboard-drawing <1|2> <180|1800>\n".utf8))
    exit(2)
}
let initialFootprint = footprintMiB()
let width = 1160 * scale, height = 760 * scale
let colorSpace = CGColorSpaceCreateDeviceRGB()
let gradient = CGGradient(colorSpace: colorSpace, colorComponents: [0.2, 0.4, 0.7, 0, 0.2, 0.4, 0.7, 0.22],
                          locations: [0, 1], count: 2)!
guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                              bytesPerRow: width * 4, space: colorSpace,
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { exit(1) }
context.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
let samples = (0..<pointCount).map { index -> CGFloat in
    let x = Double(index) / Double(pointCount - 1)
    return 0.5 + 0.22 * sin(x * 39) + 0.14 * cos(x * 11)
}
let font = CTFontCreateWithName("Helvetica" as CFString, 10, nil)
let ticks = (0..<5).map { index in
    CTLineCreateWithAttributedString(NSAttributedString(string: String(index * 25),
        attributes: [.init(kCTFontAttributeName as String): font]))
}
var elapsed = [Double]()
var cpu = [Double]()
for frame in 0..<65 {
    let beforeCPU = millisecondsOfCPU()
    let start = DispatchTime.now().uptimeNanoseconds
    autoreleasepool { drawDashboard(in: context, samples: samples, offset: frame, ticks: ticks, gradient: gradient) }
    let wallMs = Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
    let cpuMs = millisecondsOfCPU() - beforeCPU
    if frame >= 5 {
        elapsed.append(wallMs)
        cpu.append(cpuMs)
    }
}
elapsed.sort()
print(String(format: "%dx %d points: wall p50 %.2f ms, p95 %.2f ms, mean CPU %.2f ms, footprint %.2f -> %.2f MiB",
             scale, pointCount, (elapsed[29] + elapsed[30]) / 2, elapsed[56],
             cpu.reduce(0, +) / Double(cpu.count), initialFootprint, footprintMiB()))
