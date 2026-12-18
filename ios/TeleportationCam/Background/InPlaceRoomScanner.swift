import CoreGraphics
import Foundation
import simd

/// Exact iOS port of `animecam/room_scan.py`:
/// Builds a full-size mosaic while user leans side-to-side in front of a fixed camera.
public final class InPlaceRoomScanner: @unchecked Sendable {
    public struct Preview: Equatable, Sendable {
        public let sessionID: UUID
        public let coverage: Double
        public let hint: String
        public let ready: Bool
        public let filled: Bool
        public let previewImage: PixelFrame

        public var canFill: Bool {
            !ready && coverage >= 0.94
        }

        public static func == (lhs: Preview, rhs: Preview) -> Bool {
            lhs.sessionID == rhs.sessionID &&
            lhs.coverage == rhs.coverage &&
            lhs.hint == rhs.hint &&
            lhs.ready == rhs.ready &&
            lhs.filled == rhs.filled
        }
    }

    public let sessionID: UUID
    public let width: Int
    public let height: Int
    public let gridWidth: Int
    public let gridHeight: Int

    private var known: [Bool]
    private var streak: [UInt8]
    private var sampleMask: [Bool]
    private var referenceGrid: [UInt8] // RGB8 * gridWidth * gridHeight
    private var previousGrid: [UInt8]?
    private var mosaicBGRA: [UInt8]
    private var lastUpdateTime: TimeInterval?
    private var filledFlag: Bool = false

    public private(set) var preview: Preview

    public init(sessionID: UUID = UUID(), width: Int, height: Int) {
        self.sessionID = sessionID
        self.width = width
        self.height = height
        let scale = min(1.0, 320.0 / Double(width), 240.0 / Double(height))
        self.gridWidth = max(1, Int((Double(width) * scale).rounded()))
        self.gridHeight = max(1, Int((Double(height) * scale).rounded()))
        let gridCount = gridWidth * gridHeight
        self.known = [Bool](repeating: false, count: gridCount)
        self.streak = [UInt8](repeating: 0, count: gridCount)
        var mask = [Bool](repeating: false, count: gridCount)
        for y in 0..<gridHeight {
            for x in 0..<gridWidth {
                mask[y * gridWidth + x] = ((x * 7 + y * 3) % 11) == 0
            }
        }
        self.sampleMask = mask
        self.referenceGrid = [UInt8](repeating: 0, count: gridCount * 3)
        self.mosaicBGRA = [UInt8](repeating: 0, count: width * height * 4)
        for i in stride(from: 3, to: mosaicBGRA.count, by: 4) {
            mosaicBGRA[i] = 255
        }
        self.preview = Preview(
            sessionID: sessionID,
            coverage: 0,
            hint: "Giữ iPhone cố định, nghiêng người sang hai bên.",
            ready: false,
            filled: false,
            previewImage: PixelFrame.solid(width: gridWidth, height: gridHeight, b: 88, g: 64, r: 39)
        )
        publish(hint: "Giữ iPhone cố định, nghiêng người sang hai bên.")
    }

    public func update(
        frame: PixelFrame,
        maskCanonical: [Float],
        handLandmarks: [[SIMD3<Float>]],
        faceLandmarks: [SIMD3<Float>]?,
        now: TimeInterval
    ) {
        guard frame.width == width, frame.height == height, maskCanonical.count == width * height else { return }
        if preview.ready { return }
        if let last = lastUpdateTime, now - last < 0.095 { return }
        if let last = lastUpdateTime, now - last > 0.45 {
            for i in 0..<streak.count { streak[i] = 0 }
            previousGrid = nil
        }
        lastUpdateTime = now

        for v in maskCanonical where !v.isFinite {
            pause(hint: "Đang chờ nhận diện ổn định.")
            return
        }

        guard let blocked = buildBlockedGrid(maskCanonical: maskCanonical, handLandmarks: handLandmarks, faceLandmarks: faceLandmarks) else {
            pause(hint: "Đang chờ nhận diện ổn định.")
            return
        }

        let smallRGB = downsampleRGB(frame: frame)
        let meanBrightness = smallRGB.reduce(0.0) { $0 + Double($1) } / Double(smallRGB.count)
        if meanBrightness <= 8.0 || meanBrightness >= 247.0 {
            pause(hint: "Kiểm tra ánh sáng trong phòng.")
            return
        }

        let gridCount = gridWidth * gridHeight
        var knownCount = 0
        var overlapIndices: [Int] = []
        overlapIndices.reserveCapacity(gridCount / 2)
        for i in 0..<gridCount {
            if known[i] {
                knownCount += 1
                if !blocked[i] {
                    overlapIndices.append(i)
                }
            }
        }

        var offsetB = 0
        var offsetG = 0
        var offsetR = 0

        if knownCount > 0 {
            let knownRatio = Double(knownCount) / Double(gridCount)
            let overlapRatio = Double(overlapIndices.count) / Double(gridCount)
            if overlapRatio < min(0.04, knownRatio * 0.25) {
                pause(hint: "Di chuyển chậm hơn để thấy cả phần nền đã quét.")
                return
            }

            var selected = overlapIndices.filter { sampleMask[$0] }
            if selected.count < 100 { selected = overlapIndices }

            var dB = [Int]()
            var dG = [Int]()
            var dR = [Int]()
            dB.reserveCapacity(selected.count)
            dG.reserveCapacity(selected.count)
            dR.reserveCapacity(selected.count)
            for idx in selected {
                let p = idx * 3
                dB.append(Int(referenceGrid[p]) - Int(smallRGB[p]))
                dG.append(Int(referenceGrid[p + 1]) - Int(smallRGB[p + 1]))
                dR.append(Int(referenceGrid[p + 2]) - Int(smallRGB[p + 2]))
            }
            dB.sort(); dG.sort(); dR.sort()
            offsetB = dB[dB.count / 2]
            offsetG = dG[dG.count / 2]
            offsetR = dR[dR.count / 2]

            if max(abs(offsetB), abs(offsetG), abs(offsetR)) > 24 {
                pause(hint: "Cảnh đã thay đổi. Giữ yên camera hoặc quét lại.")
                return
            }
            var mismatch = 0
            for idx in selected {
                let p = idx * 3
                let eb = abs((Int(referenceGrid[p]) - Int(smallRGB[p])) - offsetB)
                let eg = abs((Int(referenceGrid[p + 1]) - Int(smallRGB[p + 1])) - offsetG)
                let er = abs((Int(referenceGrid[p + 2]) - Int(smallRGB[p + 2])) - offsetR)
                if max(eb, eg, er) > 18 { mismatch += 1 }
            }
            if Double(mismatch) / Double(selected.count) > 0.22 {
                pause(hint: "Cảnh đã thay đổi. Giữ yên camera hoặc quét lại.")
                return
            }
        }

        if let prev = previousGrid {
            for i in 0..<gridCount {
                let p = i * 3
                let diff = max(
                    abs(Int(smallRGB[p]) - Int(prev[p])),
                    abs(Int(smallRGB[p + 1]) - Int(prev[p + 1])),
                    abs(Int(smallRGB[p + 2]) - Int(prev[p + 2]))
                )
                if diff > 10 {
                    streak[i] = 0
                }
            }
        }
        previousGrid = smallRGB

        var newlyCaptured = [Bool](repeating: false, count: gridCount)
        var anyNew = false
        for i in 0..<gridCount {
            if blocked[i] || known[i] {
                streak[i] = 0
            } else {
                streak[i] = streak[i] < 250 ? streak[i] + 1 : 250
                if streak[i] >= 4 {
                    newlyCaptured[i] = true
                    anyNew = true
                }
            }
        }

        guard anyNew else {
            if knownCount > 0 && !preview.hint.hasPrefix("Nghiêng") {
                publish(hint: "Nghiêng sang bên để lộ vùng kẻ sọc.")
            }
            return
        }

        for y in 0..<height {
            let gy = min(gridHeight - 1, (y * gridHeight) / height)
            for x in 0..<width {
                let gx = min(gridWidth - 1, (x * gridWidth) / width)
                if newlyCaptured[gy * gridWidth + gx] {
                    let idx = (y * width + x) * 4
                    mosaicBGRA[idx] = UInt8(min(max(Int(frame.bgraData[idx]) + offsetB, 0), 255))
                    mosaicBGRA[idx + 1] = UInt8(min(max(Int(frame.bgraData[idx + 1]) + offsetG, 0), 255))
                    mosaicBGRA[idx + 2] = UInt8(min(max(Int(frame.bgraData[idx + 2]) + offsetR, 0), 255))
                    mosaicBGRA[idx + 3] = 255
                }
            }
        }

        for i in 0..<gridCount where newlyCaptured[i] {
            let p = i * 3
            referenceGrid[p] = UInt8(min(max(Int(smallRGB[p]) + offsetB, 0), 255))
            referenceGrid[p + 1] = UInt8(min(max(Int(smallRGB[p + 1]) + offsetG, 0), 255))
            referenceGrid[p + 2] = UInt8(min(max(Int(smallRGB[p + 2]) + offsetR, 0), 255))
            known[i] = true
        }

        let allDone = known.allSatisfy { $0 }
        publish(hint: allDone ? "Chạm khoanh vùng cần quét lại, hoặc dùng ảnh này." : "Nghiêng sang bên để lộ vùng kẻ sọc.")
    }

    public func rescan(normalizedBounds: CGRect) {
        guard preview.ready else { return }
        let x1 = normalizedBounds.minX
        let y1 = normalizedBounds.minY
        let x2 = normalizedBounds.maxX
        let y2 = normalizedBounds.maxY
        guard x1 >= 0, x1 < x2, x2 <= 1, y1 >= 0, y1 < y2, y2 <= 1 else { return }

        let gx1 = Int(x1 * Double(gridWidth))
        let gy1 = Int(y1 * Double(gridHeight))
        let gx2 = min(gridWidth, Int(ceil(x2 * Double(gridWidth))))
        let gy2 = min(gridHeight, Int(ceil(y2 * Double(gridHeight))))
        for gy in gy1..<gy2 {
            for gx in gx1..<gx2 {
                known[gy * gridWidth + gx] = false
                streak[gy * gridWidth + gx] = 0
            }
        }
        previousGrid = nil
        filledFlag = false

        for y in 0..<height {
            let gy = min(gridHeight - 1, (y * gridHeight) / height)
            for x in 0..<width {
                let gx = min(gridWidth - 1, (x * gridWidth) / width)
                if !known[gy * gridWidth + gx] {
                    let idx = (y * width + x) * 4
                    mosaicBGRA[idx] = 0
                    mosaicBGRA[idx + 1] = 0
                    mosaicBGRA[idx + 2] = 0
                    mosaicBGRA[idx + 3] = 255
                }
            }
        }
        publish(hint: "Nghiêng sang bên để lộ vùng kẻ sọc.")
    }

    public func fillMissingGaps() {
        guard preview.canFill else { return }
        var filledGrid = referenceGrid
        var filledKnown = known
        // Harmonic neighborhood diffusion fill on unknown grid cells (<= 6%)
        for _ in 0..<12 {
            let snapshot = filledGrid
            let knownSnap = filledKnown
            for y in 0..<gridHeight {
                for x in 0..<gridWidth {
                    let idx = y * gridWidth + x
                    if known[idx] { continue }
                    var sb = 0, sg = 0, sr = 0, count = 0
                    for dy in -2...2 {
                        for dx in -2...2 {
                            let nx = x + dx, ny = y + dy
                            guard nx >= 0, nx < gridWidth, ny >= 0, ny < gridHeight else { continue }
                            let nIdx = ny * gridWidth + nx
                            if knownSnap[nIdx] {
                                let p = nIdx * 3
                                sb += Int(snapshot[p])
                                sg += Int(snapshot[p + 1])
                                sr += Int(snapshot[p + 2])
                                count += 1
                            }
                        }
                    }
                    if count > 0 {
                        let p = idx * 3
                        filledGrid[p] = UInt8(sb / count)
                        filledGrid[p + 1] = UInt8(sg / count)
                        filledGrid[p + 2] = UInt8(sr / count)
                        filledKnown[idx] = true
                    }
                }
            }
        }

        for y in 0..<height {
            let gy = min(gridHeight - 1, (y * gridHeight) / height)
            for x in 0..<width {
                let gx = min(gridWidth - 1, (x * gridWidth) / width)
                let gIdx = gy * gridWidth + gx
                if !known[gIdx] {
                    let p = gIdx * 3
                    let idx = (y * width + x) * 4
                    mosaicBGRA[idx] = filledGrid[p]
                    mosaicBGRA[idx + 1] = filledGrid[p + 1]
                    mosaicBGRA[idx + 2] = filledGrid[p + 2]
                    mosaicBGRA[idx + 3] = 255
                }
            }
        }
        filledFlag = true
        publish(hint: "Đã vá vùng thiếu từ màu xung quanh. Kiểm tra ảnh trước khi dùng.", filled: true)
    }

    public func finalizeResult(for reviewedPreview: Preview) -> PixelFrame? {
        guard preview.ready, reviewedPreview == preview else { return nil }
        return PixelFrame(width: width, height: height, bgraData: mosaicBGRA)
    }

    private func pause(hint: String) {
        previousGrid = nil
        for i in 0..<streak.count { streak[i] = 0 }
        if preview.hint != hint {
            publish(hint: hint, filled: filledFlag)
        }
    }

    private func publish(hint: String, filled: Bool = false) {
        let coverage = Double(known.reduce(0) { $0 + ($1 ? 1 : 0) }) / Double(known.count)
        let ready = filled || coverage >= 1.0
        var previewBytes = [UInt8](repeating: 255, count: gridWidth * gridHeight * 4)
        for y in 0..<gridHeight {
            let sy = min(height - 1, (y * height) / gridHeight)
            for x in 0..<gridWidth {
                let gIdx = y * gridWidth + x
                let dst = gIdx * 4
                if !ready && !known[gIdx] {
                    if ((x + y) % 20) < 6 {
                        previewBytes[dst] = 155; previewBytes[dst + 1] = 115; previewBytes[dst + 2] = 72
                    } else {
                        previewBytes[dst] = 88; previewBytes[dst + 1] = 64; previewBytes[dst + 2] = 39
                    }
                } else {
                    let sx = min(width - 1, (x * width) / gridWidth)
                    let src = (sy * width + sx) * 4
                    previewBytes[dst] = mosaicBGRA[src]
                    previewBytes[dst + 1] = mosaicBGRA[src + 1]
                    previewBytes[dst + 2] = mosaicBGRA[src + 2]
                }
            }
        }
        let previewFrame = PixelFrame(width: gridWidth, height: gridHeight, bgraData: previewBytes)
        preview = Preview(
            sessionID: sessionID,
            coverage: coverage,
            hint: hint,
            ready: ready,
            filled: filled,
            previewImage: previewFrame
        )
    }

    private func downsampleRGB(frame: PixelFrame) -> [UInt8] {
        var rgb = [UInt8](repeating: 0, count: gridWidth * gridHeight * 3)
        for y in 0..<gridHeight {
            let sy = min(height - 1, (y * height) / gridHeight)
            for x in 0..<gridWidth {
                let sx = min(width - 1, (x * width) / gridWidth)
                let src = (sy * width + sx) * 4
                let dst = (y * gridWidth + x) * 3
                rgb[dst] = frame.bgraData[src]
                rgb[dst + 1] = frame.bgraData[src + 1]
                rgb[dst + 2] = frame.bgraData[src + 2]
            }
        }
        return rgb
    }

    private func buildBlockedGrid(
        maskCanonical: [Float],
        handLandmarks: [[SIMD3<Float>]],
        faceLandmarks: [SIMD3<Float>]?
    ) -> [Bool]? {
        let gridCount = gridWidth * gridHeight
        var rawBlocked = [Bool](repeating: false, count: gridCount)
        var occupiedCount = 0

        for gy in 0..<gridHeight {
            let sy = min(height - 1, (gy * height) / gridHeight)
            for gx in 0..<gridWidth {
                let sx = min(width - 1, (gx * width) / gridWidth)
                if maskCanonical[sy * width + sx] > 0.015 {
                    rawBlocked[gy * gridWidth + gx] = true
                    occupiedCount += 1
                }
            }
        }

        var groups = handLandmarks
        if let face = faceLandmarks, !face.isEmpty {
            groups.append(face)
        }
        if !groups.isEmpty && (Double(occupiedCount) / Double(gridCount)) < 0.005 {
            return nil
        }

        for group in groups {
            guard !group.isEmpty else { return nil }
            var minX = Float.greatestFiniteMagnitude
            var minY = Float.greatestFiniteMagnitude
            var maxX = -Float.greatestFiniteMagnitude
            var maxY = -Float.greatestFiniteMagnitude
            for p in group {
                guard p.x.isFinite && p.y.isFinite else { return nil }
                let cx = min(max(p.x, 0), 1)
                let cy = min(max(p.y, 0), 1)
                minX = min(minX, cx); maxX = max(maxX, cx)
                minY = min(minY, cy); maxY = max(maxY, cy)
            }
            let x0 = max(0, Int(minX * Float(gridWidth)))
            let y0 = max(0, Int(minY * Float(gridHeight)))
            let x1 = min(gridWidth - 1, Int(maxX * Float(gridWidth)))
            let y1 = min(gridHeight - 1, Int(maxY * Float(gridHeight)))
            for gy in y0...y1 {
                for gx in x0...x1 {
                    rawBlocked[gy * gridWidth + gx] = true
                }
            }
        }

        // 9x9 safety dilation
        var dilated = [Bool](repeating: false, count: gridCount)
        for gy in 0..<gridHeight {
            for gx in 0..<gridWidth where rawBlocked[gy * gridWidth + gx] {
                for dy in -4...4 {
                    let ny = gy + dy
                    guard ny >= 0, ny < gridHeight else { continue }
                    for dx in -4...4 {
                        let nx = gx + dx
                        if nx >= 0 && nx < gridWidth {
                            dilated[ny * gridWidth + nx] = true
                        }
                    }
                }
            }
        }
        return dilated
    }
}
