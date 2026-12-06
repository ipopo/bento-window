import Foundation

// 确定性 SplitMix64 PRNG：失败时输出 seed 可 100% 复现
struct Rng {
  var state: UInt64
  mutating func next() -> UInt64 {
    state &+= 0x9E3779B97F4A7C15
    var z = state
    z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
    z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
    return z ^ (z >> 31)
  }
  mutating func int(_ range: ClosedRange<Int>) -> Int {
    let span = UInt64(range.upperBound - range.lowerBound + 1)
    return range.lowerBound + Int(next() % span)
  }
  mutating func double(_ lo: Double, _ hi: Double) -> Double {
    let u = Double(next() >> 11) / Double(1 << 53)
    return lo + u * (hi - lo)
  }
  mutating func shuffle<T>(_ arr: inout [T]) {
    guard arr.count > 1 else { return }
    for i in stride(from: arr.count - 1, through: 1, by: -1) {
      let j = int(0...i)
      arr.swapAt(i, j)
    }
  }
}

private var passed = 0
private var failed = 0

private func check(_ cond: @autoclosure () -> Bool, _ msg: String) -> Bool {
  if !cond() {
    fputs("FAIL: \(msg)\n", stderr)
    return false
  }
  return true
}

private func prop(_ name: String, trials: Int, seed: UInt64, _ body: (inout Rng, Int) -> Bool) {
  var rng = Rng(state: seed)
  for t in 0..<trials {
    if !body(&rng, t) {
      fputs("  ✗ \(name) failed on trial \(t) (seed=\(seed))\n", stderr)
      failed += 1
      return
    }
  }
  passed += 1
  print("  ✓ \(name) (\(trials) trials)")
}

@main
struct PropertyTestRunner {
  static func main() {
    let baseSeed = UInt64(ProcessInfo.processInfo.environment["BENTO_TEST_SEED"] ?? "20261206") ?? 20261206
    print("Running Bento Window property tests (seed=\(baseSeed))...")

    // P1: 边缘取整无缝无重叠（修过 1512px / 2304px 细缝与 1px 重叠）
    prop("P1 像素边缘取整：零重叠、精确 gap、gap=0 面积守恒", trials: 600, seed: baseSeed ^ 1) { rng, _ in
      let w = Double(rng.int(400...5120))
      let h = Double(rng.int(400...3200))
      let ox = Double(rng.int(-2000...2000))
      let oy = Double(rng.int(-2000...2000))
      let count = rng.int(1...10)
      let gap = Double(rng.int(0...24))
      let area = Rect(x: ox, y: oy, width: w, height: h)
      let grid = layoutFor(count, area: area, gap: gap)
      let frames = computeFrames(grid, area: area, gap: gap)
      guard check(frames.count == count, "frame count mismatch") else { return false }
      for i in 0..<frames.count {
        let a = frames[i].rect
        guard check(a.width > 0 && a.height > 0, "non-positive frame \(a)") else { return false }
        guard check(a.x >= ox + gap && a.y >= oy + gap, "out of left/top gap") else { return false }
        guard check(a.x + a.width <= ox + w - gap + 1 && a.y + a.height <= oy + h - gap + 1, "out of right/bottom gap") else { return false }
        for j in (i + 1)..<frames.count {
          let b = frames[j].rect
          let ovX = min(a.x + a.width, b.x + b.width) - max(a.x, b.x)
          let ovY = min(a.y + a.height, b.y + b.height) - max(a.y, b.y)
          guard check(ovX <= 0 || ovY <= 0, "overlap \(a) vs \(b)") else { return false }
        }
      }
      if gap == 0 {
        let sumArea = frames.reduce(0.0) { $0 + $1.rect.width * $1.rect.height }
        guard check(sumArea == w * h, "area \(sumArea) != \(w * h)") else { return false }
      }
      return true
    }

    // P2: 竖屏自动转置与阅读序重编号（修过竖屏细长条与槽位乱序）
    prop("P2 布局选择最优性 & 阅读序编号单调性", trials: 500, seed: baseSeed ^ 2) { rng, _ in
      let w = Double(rng.int(500...4000))
      let h = Double(rng.int(500...4000))
      let count = rng.int(1...10)
      let area = Rect(x: 0, y: 0, width: w, height: h)
      let chosen = layoutFor(count, area: area, gap: 0)
      let base = baseLayout(count)
      let flipped = renumber(transpose(base))
      let pChosen = aspectPenalty(chosen, area: area, gap: 0)
      guard check(pChosen <= min(aspectPenalty(base, area: area, gap: 0), aspectPenalty(flipped, area: area, gap: 0)) + 1e-12, "not optimal") else { return false }
      var seenFlipped: [Int] = []
      for row in flipped {
        for n in row where n > 0 && !seenFlipped.contains(n) { seenFlipped.append(n) }
      }
      let chosenSet = Set(chosen.flatMap { $0 }.filter { $0 > 0 })
      return check(seenFlipped == Array(1...count), "flipped reading order broken: \(seenFlipped)")
        && check(chosenSet == Set(1...count), "chosen slots broken: \(chosenSet)")
    }

    // P3: 5 窗 50/50 比例不变量（修过 3 等列导致大窗过窄）
    prop("P3 5 窗横屏左侧 2×2 占 50%、右侧大窗占 50%", trials: 300, seed: baseSeed ^ 3) { rng, _ in
      let w = Double(rng.int(1200...5120) / 4 * 4)  // 4 的倍数保证精确整除
      let h = Double(rng.int(700...2000) / 2 * 2)
      if w / h < 1.3 { return true }
      let area = Rect(x: 0, y: 0, width: w, height: h)
      let frames = computeFrames(layoutFor(5, area: area, gap: 0), area: area, gap: 0)
      guard check(frames.count == 5, "expected 5 frames") else { return false }
      let big = frames[4].rect
      return check(big.x == w / 2 && big.width == w / 2 && big.height == h, "5th big tile not 50/50: \(big)")
        && check(frames[0].rect.width == w / 4 && frames[0].rect.height == h / 2, "small tile not 1/4x1/2")
    }

    // P4: screenOf 最大重叠面积（修过窗口底边悬空中心落死区错配主屏）
    prop("P4 screenOf 悬空窗口永远归属最大重叠面积屏幕", trials: 500, seed: baseSeed ^ 4) { rng, _ in
      let s1 = ScreenInfo(id: "1", frame: Rect(x: 0, y: 0, width: 1512, height: 982), visible: Rect(x: 0, y: 33, width: 1512, height: 949))
      let s2 = ScreenInfo(id: "2", frame: Rect(x: 1512, y: -400, width: 1296, height: 2304), visible: Rect(x: 1512, y: -370, width: 1296, height: 2274))
      let screens = [s1, s2]
      // 故意生成大量在竖屏 s2 底边外悬空的窗口（中心在屏幕外，但与 s2 有重叠）
      let winH = Double(rng.int(300...1000))
      let overlapH = Double(rng.int(20...Int(winH)))
      let r = Rect(x: Double(rng.int(1520...2200)), y: 1904 - overlapH, width: Double(rng.int(200...600)), height: winH)
      return check(screenOf(r, screens: screens)?.id == "2", "hanging window on s2 misattributed")
    }

    // P5: 层叠窗口精确匹配 + 贪心反例验证（修过 20px cascade 错配与贪心丢窗反例）
    prop("P5 层叠窗口精确最小权最大基数匹配（含贪心反例）", trials: 500, seed: baseSeed ^ 5) { rng, t in
      if t == 0 {
        // 显式验证贪心反例：CG=[0, 35], AX=[30, 70]（贪心先锁 35↔30 会丢掉 0）
        let cg = [Rect(x: 0, y: 0, width: 500, height: 400), Rect(x: 35, y: 0, width: 500, height: 400)]
        let ax = [(Rect(x: 30, y: 0, width: 500, height: 400), true), (Rect(x: 70, y: 0, width: 500, height: 400), true)]
        let m = matchGroup(cg, ax)
        return check(m.count == 2 && m[0] == 0 && m[1] == 1, "greedy counterexample failed: \(m)")
      }
      let n = rng.int(2...8)
      let baseX = Double(rng.int(0...1000)), baseY = Double(rng.int(0...600))
      // 20px cascade 偏移（小于容差 40）+ 微小噪声（±3px）
      let cg = (0..<n).map { i in Rect(x: baseX + Double(i * 20), y: baseY + Double(i * 20), width: 600, height: 400) }
      var perm = Array(0..<n)
      rng.shuffle(&perm)
      let ax = perm.map { origIdx -> (Rect, Bool) in
        let c = cg[origIdx]
        return (Rect(x: c.x + rng.double(-3, 3), y: c.y + rng.double(-3, 3), width: c.width, height: c.height), true)
      }
      let m = matchGroup(cg, ax)
      guard check(m.count == n, "matched \(m.count)/\(n)") else { return false }
      for i in 0..<n {
        guard check(perm[m[i]!] == i, "swapped slot \(i) -> \(perm[m[i]!])") else { return false }
      }
      return true
    }

    // P6: 飞书 WatermarkWidget 不可平铺覆盖层隔离
    prop("P6 同坐标不可平铺覆盖层永不被选中", trials: 400, seed: baseSeed ^ 6) { rng, _ in
      let n = rng.int(1...6)
      let cg = (0..<n).map { i in Rect(x: Double(i * 100), y: 100, width: 800, height: 600) }
      var ax: [(Rect, Bool)] = []
      var eligibleIndices = Set<Int>()
      for r in cg {
        // 先放一个 0 距离的不可平铺覆盖层，再放真正可平铺的主窗
        ax.append((r, false))
        eligibleIndices.insert(ax.count)
        ax.append((r, true))
      }
      let m = matchGroup(cg, ax)
      guard check(m.count == n, "should match all \(n)") else { return false }
      return m.values.allSatisfy { eligibleIndices.contains($0) }
    }

    // P7: 同 pid 同坐标多 CG 窗口（飞书 69331/69334）随机打乱顺序仍输出恒定主窗 id
    prop("P7 同坐标多 CG 窗口按 id 排序后输出恒定", trials: 400, seed: baseSeed ^ 7) { rng, _ in
      let rect = Rect(x: 748, y: -1410, width: 1280, height: 1410)
      var cgs = [
        WinInfo(id: "69331", pid: 13015, appName: "飞书", rect: rect),
        WinInfo(id: "69334", pid: 13015, appName: "飞书", rect: rect),
        WinInfo(id: "69340", pid: 13015, appName: "飞书", rect: rect),
      ]
      rng.shuffle(&cgs)
      let sorted = cgs.sorted { (Int($0.id) ?? 0) < (Int($1.id) ?? 0) }
      let m = matchGroup(sorted.map(\.rect), [(rect, true)])
      return check(m.count == 1 && sorted[m.keys.first!].id == "69331", "unstable id chosen")
    }

    // P8: Dia/Chromium 移窗回读复核（最小宽度钳制不误报，原地未动必报错）
    prop("P8 Dia/Chromium 回读校验：入槽+移动判成功，未动判失败", trials: 400, seed: baseSeed ^ 8) { rng, _ in
      let from = Rect(x: Double(rng.int(-500...500)), y: Double(rng.int(-500...500)), width: 1280, height: 1410)
      let target = Rect(x: from.x + Double(rng.int(100...800)), y: from.y, width: 360, height: 705)
      // 模拟被最小宽度 500px 钳住但位置已精准入槽且报错码 -25204
      let clamped = Rect(x: target.x + rng.double(-5, 5), y: target.y + rng.double(-5, 5), width: 500, height: 705)
      let okClamped = verifySetResult(from: from, target: target, actual: clamped, errCode: -25204)
      // 模拟完全未移动且报错码 -25204
      let failUnmoved = !verifySetResult(from: from, target: target, actual: from, errCode: -25204)
      let failNil = !verifySetResult(from: from, target: target, actual: nil, errCode: -25204)
      return check(okClamped && failUnmoved && failNil, "verifySetResult invariant broken")
    }

    // P9: Position-Aware Toggle 状态机 & 多屏隔离 & TTL 过期
    prop("P9 Toggle 状态机（完整还原 / 拖乱保留原位再还原 / 双屏隔离 / TTL）", trials: 300, seed: baseSeed ^ 9) { rng, _ in
      let s1 = ScreenInfo(id: "1", frame: Rect(x: 0, y: 0, width: 2560, height: 1440), visible: Rect(x: 0, y: 30, width: 2560, height: 1410))
      let s2 = ScreenInfo(id: "2", frame: Rect(x: 2560, y: 0, width: 1512, height: 982), visible: Rect(x: 2560, y: 33, width: 1512, height: 949))
      let n = rng.int(2...8)
      let origWins = (1...n).map { i in
        WinInfo(id: "\(100 + i)", pid: i, appName: "App\(i)", rect: Rect(x: Double(rng.int(0...1200)), y: Double(rng.int(30...600)), width: Double(rng.int(400...1000)), height: Double(rng.int(300...800))))
      }
      var snaps: [String: Snapshot] = [:]
      let t0 = 1_000_000.0
      // 1) 首次平铺
      let p1 = planAction(scope: "all", screen: s1, targetAppName: nil, tileable: origWins, gap: 0, snapshots: snaps, nowMs: t0)
      guard check(!p1.isRestore && p1.moves.count == n, "first pass must tile") else { return false }
      let tiledBounds = p1.moves.map { w, t in Bounds(id: w.id, x: t.x, y: t.y, width: t.width, height: t.height) }
      snaps[p1.cacheKey] = Snapshot(savedAt: t0, ids: p1.ids, windows: p1.originals, tiled: tiledBounds)
      // 同时写入另一块屏 s2 快照，验证互不干扰
      let k2 = snapshotCacheKey(scope: "all", screenId: s2.id, app: nil)
      guard check(p1.cacheKey != k2, "screen cache keys collided") else { return false }

      // 2) 容差内字符格抖动（≤30px）→ 必须命中 Restore 且还原回 origWins
      let jittered = p1.moves.map { w, t in
        WinInfo(id: w.id, pid: w.pid, appName: w.appName, rect: Rect(x: t.x + rng.double(-20, 20), y: t.y + rng.double(-20, 20), width: t.width, height: t.height))
      }
      let pRestore = planAction(scope: "all", screen: s1, targetAppName: nil, tileable: jittered, gap: 0, snapshots: snaps, nowMs: t0 + 5000)
      guard check(pRestore.isRestore && pRestore.moves.count == n, "intact grid must restore") else { return false }
      let origById = Dictionary(uniqueKeysWithValues: origWins.map { ($0.id, $0.rect) })
      for (w, target) in pRestore.moves {
        guard check(origById[w.id] == target, "restore target mismatch") else { return false }
      }

      // 3) 拖乱第 1 个窗口（偏移 120px > 30）→ 必须走 Re-tile 且保留最初的 originals
      var disturbed = jittered
      disturbed[0] = WinInfo(id: disturbed[0].id, pid: disturbed[0].pid, appName: disturbed[0].appName, rect: Rect(x: disturbed[0].rect.x + 120, y: disturbed[0].rect.y, width: disturbed[0].rect.width, height: disturbed[0].rect.height))
      let pRetile = planAction(scope: "all", screen: s1, targetAppName: nil, tileable: disturbed, gap: 0, snapshots: snaps, nowMs: t0 + 10_000)
      guard check(!pRetile.isRestore && pRetile.originals == p1.originals, "disturbed re-tile lost original bounds") else { return false }

      // 4) 超过 12h TTL → 过期不再 Restore
      let pExpired = planAction(scope: "all", screen: s1, targetAppName: nil, tileable: jittered, gap: 0, snapshots: snaps, nowMs: t0 + snapshotTtlMs + 1)
      return check(!pExpired.isRestore, "expired snapshot should not restore")
    }

    // P10: 超大 gap 安全降级 & >10 窗截断计数
    prop("P10 超大 gap 安全降级 & >10 窗截断计数准确", trials: 300, seed: baseSeed ^ 10) { rng, _ in
      let s = ScreenInfo(id: "1", frame: Rect(x: 0, y: 0, width: 1200, height: 800), visible: Rect(x: 0, y: 30, width: 1200, height: 770))
      let total = rng.int(11...18)
      let wins = (1...total).map { i in WinInfo(id: "\(i)", pid: i, appName: "A", rect: Rect(x: 0, y: 30, width: 400, height: 400)) }
      let pCut = planAction(scope: "all", screen: s, targetAppName: nil, tileable: wins, gap: 0, snapshots: [:], nowMs: 1000)
      let pBigGap = planAction(scope: "all", screen: s, targetAppName: nil, tileable: wins, gap: 500, snapshots: [:], nowMs: 1000)
      return check(pCut.moves.count == maxWindows && pCut.extraCount == total - maxWindows, "truncation mismatch")
        && check(pBigGap.moves.isEmpty && pBigGap.errorHud != nil, "huge gap must fail safely")
    }

    // 反例可执行验证（证明我们识别出的真实隐式不变量边界）
    prop("C2/C3 反例验证：近方形横屏(1.0<W/H<1.2)转置 & 窗口减少时快照失效", trials: 1, seed: baseSeed ^ 11) { _, _ in
      // 反例 C2: 1100×1000 是横屏(W>H)，但 W/H=1.1 < TILE_ASPECT(1.2)，layoutFor(2) 仍会选择转置 [[1],[2]]
      let nearSquareLandscape = Rect(x: 0, y: 0, width: 1100, height: 1000)
      let g2 = layoutFor(2, area: nearSquareLandscape, gap: 0)
      let c2Confirmed = (g2 == [[1], [2]])

      // 反例 C3: 平铺 3 窗后关闭 1 窗，snapshot.ids != currentIds 导致失去还原能力
      let s = ScreenInfo(id: "1", frame: Rect(x: 0, y: 0, width: 1600, height: 1000), visible: Rect(x: 0, y: 0, width: 1600, height: 1000))
      let w3 = (1...3).map { i in WinInfo(id: "\(i)", pid: i, appName: "A", rect: Rect(x: 0, y: 0, width: 500, height: 500)) }
      let p1 = planAction(scope: "all", screen: s, targetAppName: nil, tileable: w3, gap: 0, snapshots: [:], nowMs: 100)
      let snap = Snapshot(savedAt: 100, ids: p1.ids, windows: p1.originals, tiled: p1.moves.map { Bounds(id: $0.win.id, x: $0.target.x, y: $0.target.y, width: $0.target.width, height: $0.target.height) })
      let p2 = planAction(scope: "all", screen: s, targetAppName: nil, tileable: Array(w3.prefix(2)), gap: 0, snapshots: [p1.cacheKey: snap], nowMs: 200)
      let c3Confirmed = !p2.isRestore
      return check(c2Confirmed && c3Confirmed, "counterexamples should hold")
    }

    print("\nSummary: \(passed) properties passed, \(failed) failed.")
    if failed > 0 { exit(1) }
  }
}
