import Foundation

// Deterministic SplitMix64 PRNG so any failure is reproducible from its seed.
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

    // P1: Edge rounding prevents hairline gaps and 1px overlaps.
    prop("P1 pixel edge rounding: zero overlap, exact gaps, area conservation at gap=0", trials: 600, seed: baseSeed ^ 1) { rng, _ in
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

    // P2: Portrait transpose optimality and reading-order renumbering.
    prop("P2 layout selection optimality & monotonic reading-order numbering", trials: 500, seed: baseSeed ^ 2) { rng, _ in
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

    // P3: 5-window 50/50 split invariant.
    prop("P3 5-window landscape grid: left 2x2 is 50%, right main tile is 50%", trials: 300, seed: baseSeed ^ 3) { rng, _ in
      let w = Double(rng.int(1200...5120) / 4 * 4)  // Multiple of 4 for exact integer division.
      let h = Double(rng.int(700...2000) / 2 * 2)
      if w / h < 1.3 { return true }
      let area = Rect(x: 0, y: 0, width: w, height: h)
      let frames = computeFrames(layoutFor(5, area: area, gap: 0), area: area, gap: 0)
      guard check(frames.count == 5, "expected 5 frames") else { return false }
      let big = frames[4].rect
      return check(big.x == w / 2 && big.width == w / 2 && big.height == h, "5th big tile not 50/50: \(big)")
        && check(frames[0].rect.width == w / 4 && frames[0].rect.height == h / 2, "small tile not 1/4x1/2")
    }

    // P4: screenOf picks the display with the largest overlapping area.
    prop("P4 screenOf assigns overhanging windows to max-overlap display", trials: 500, seed: baseSeed ^ 4) { rng, _ in
      let s1 = ScreenInfo(id: "1", frame: Rect(x: 0, y: 0, width: 1512, height: 982), visible: Rect(x: 0, y: 33, width: 1512, height: 949))
      let s2 = ScreenInfo(id: "2", frame: Rect(x: 1512, y: -400, width: 1296, height: 2304), visible: Rect(x: 1512, y: -370, width: 1296, height: 2274))
      let screens = [s1, s2]
      // Generate windows hanging past the bottom edge of portrait display s2 (center outside frame, still overlapping s2).
      let winH = Double(rng.int(300...1000))
      let overlapH = Double(rng.int(20...Int(winH)))
      let r = Rect(x: Double(rng.int(1520...2200)), y: 1904 - overlapH, width: Double(rng.int(200...600)), height: winH)
      return check(screenOf(r, screens: screens)?.id == "2", "hanging window on s2 misattributed")
    }

    // P5: Exact minimum-weight maximum-cardinality matching for cascaded windows.
    prop("P5 exact matching for cascaded windows (including greedy counterexample)", trials: 500, seed: baseSeed ^ 5) { rng, t in
      if t == 0 {
        // Explicit greedy counterexample: CG=[0, 35], AX=[30, 70] (greedy locks 35<->30 and drops 0).
        let cg = [Rect(x: 0, y: 0, width: 500, height: 400), Rect(x: 35, y: 0, width: 500, height: 400)]
        let ax = [(Rect(x: 30, y: 0, width: 500, height: 400), true), (Rect(x: 70, y: 0, width: 500, height: 400), true)]
        let m = matchGroup(cg, ax)
        guard check(m.count == 2 && m[0] == 0 && m[1] == 1, "greedy counterexample failed: \(m)") else { return false }
        // Adversarial 12x12 equal-nonzero-distance overlapping windows must finish in polynomial time.
        let cg12 = Array(repeating: Rect(x: 100, y: 100, width: 600, height: 400), count: 12)
        let ax12 = Array(repeating: (Rect(x: 105, y: 105, width: 600, height: 400), true), count: 12)
        let m12 = matchGroup(cg12, ax12)
        return check(m12.count == 12 && Set(m12.values).count == 12, "12x12 overlapping match failed: \(m12.count)")
      }
      let n = rng.int(2...8)
      let baseX = Double(rng.int(0...1000)), baseY = Double(rng.int(0...600))
      // 20px cascade offset (< 40px tolerance) plus small jitter (±3px).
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

    // P6: Ineligible same-bounds overlays are never matched.
    prop("P6 same-bounds ineligible overlay is never selected", trials: 400, seed: baseSeed ^ 6) { rng, _ in
      let n = rng.int(1...6)
      let cg = (0..<n).map { i in Rect(x: Double(i * 100), y: 100, width: 800, height: 600) }
      var ax: [(Rect, Bool)] = []
      var eligibleIndices = Set<Int>()
      for r in cg {
        // Place an ineligible zero-distance overlay ahead of the real tileable window.
        ax.append((r, false))
        eligibleIndices.insert(ax.count)
        ax.append((r, true))
      }
      let m = matchGroup(cg, ax)
      guard check(m.count == n, "should match all \(n)") else { return false }
      return m.values.allSatisfy { eligibleIndices.contains($0) }
    }

    // P7: Same-PID same-bounds CG windows sort deterministically by ID.
    prop("P7 same-bounds CG windows yield deterministic ID after sorting", trials: 400, seed: baseSeed ^ 7) { rng, _ in
      let rect = Rect(x: 100, y: 100, width: 1280, height: 900)
      var cgs = [
        WinInfo(id: "1001", pid: 4200, appName: "ChatApp", rect: rect),
        WinInfo(id: "1002", pid: 4200, appName: "ChatApp", rect: rect),
        WinInfo(id: "1003", pid: 4200, appName: "ChatApp", rect: rect),
      ]
      rng.shuffle(&cgs)
      let sorted = cgs.sorted { (Int($0.id) ?? 0) < (Int($1.id) ?? 0) }
      let m = matchGroup(sorted.map(\.rect), [(rect, true)])
      return check(m.count == 1 && sorted[m.keys.first!].id == "1001", "unstable id chosen")
    }

    // P8: Readback verification for minimum-width clamped windows (e.g. Chromium-based browsers).
    prop("P8 readback verification: clamped move succeeds, unmoved fails", trials: 400, seed: baseSeed ^ 8) { rng, _ in
      let from = Rect(x: Double(rng.int(-500...500)), y: Double(rng.int(-500...500)), width: 1280, height: 1410)
      let target = Rect(x: from.x + Double(rng.int(100...800)), y: from.y, width: 360, height: 705)
      // Clamped to min-width 500px while reaching target position with AX error -25204.
      let clamped = Rect(x: target.x + rng.double(-5, 5), y: target.y + rng.double(-5, 5), width: 500, height: 705)
      let okClamped = verifySetResult(from: from, target: target, actual: clamped, errCode: -25204)
      // Unmoved window with AX error -25204 must report failure.
      let failUnmoved = !verifySetResult(from: from, target: target, actual: from, errCode: -25204)
      let failNil = !verifySetResult(from: from, target: target, actual: nil, errCode: -25204)
      return check(okClamped && failUnmoved && failNil, "verifySetResult invariant broken")
    }

    // P9: Position-aware toggle state machine, per-display isolation, and TTL expiration.
    prop("P9 toggle state machine (restore / disturbed re-tile / display isolation / TTL)", trials: 300, seed: baseSeed ^ 9) { rng, _ in
      let s1 = ScreenInfo(id: "1", frame: Rect(x: 0, y: 0, width: 2560, height: 1440), visible: Rect(x: 0, y: 30, width: 2560, height: 1410))
      let s2 = ScreenInfo(id: "2", frame: Rect(x: 2560, y: 0, width: 1512, height: 982), visible: Rect(x: 2560, y: 33, width: 1512, height: 949))
      let n = rng.int(2...8)
      let origWins = (1...n).map { i in
        WinInfo(id: "\(100 + i)", pid: i, appName: "App\(i)", rect: Rect(x: Double(rng.int(0...1200)), y: Double(rng.int(30...600)), width: Double(rng.int(400...1000)), height: Double(rng.int(300...800))))
      }
      var snaps: [String: Snapshot] = [:]
      let t0 = 1_000_000.0
      // 1) Initial tile pass.
      let p1 = planAction(scope: "all", screen: s1, targetAppName: nil, tileable: origWins, gap: 0, snapshots: snaps, nowMs: t0)
      guard check(!p1.isRestore && p1.moves.count == n, "first pass must tile") else { return false }
      let tiledBounds = p1.moves.map { w, t in Bounds(id: w.id, x: t.x, y: t.y, width: t.width, height: t.height) }
      snaps[p1.cacheKey] = Snapshot(savedAt: t0, ids: p1.ids, windows: p1.originals, tiled: tiledBounds)
      // Verify per-display snapshot keys do not collide.
      let k2 = snapshotCacheKey(scope: "all", screenId: s2.id, app: nil)
      guard check(p1.cacheKey != k2, "screen cache keys collided") else { return false }

      // 2) Small jitter within tolerance (<=30px) must trigger restore to origWins.
      let jittered = p1.moves.map { w, t in
        WinInfo(id: w.id, pid: w.pid, appName: w.appName, rect: Rect(x: t.x + rng.double(-20, 20), y: t.y + rng.double(-20, 20), width: t.width, height: t.height))
      }
      let pRestore = planAction(scope: "all", screen: s1, targetAppName: nil, tileable: jittered, gap: 0, snapshots: snaps, nowMs: t0 + 5000)
      guard check(pRestore.isRestore && pRestore.moves.count == n, "intact grid must restore") else { return false }
      let origById = Dictionary(uniqueKeysWithValues: origWins.map { ($0.id, $0.rect) })
      for (w, target) in pRestore.moves {
        guard check(origById[w.id] == target, "restore target mismatch") else { return false }
      }

      // 3) Dragging a window out of place (>30px) must re-tile while preserving originals.
      var disturbed = jittered
      disturbed[0] = WinInfo(id: disturbed[0].id, pid: disturbed[0].pid, appName: disturbed[0].appName, rect: Rect(x: disturbed[0].rect.x + 120, y: disturbed[0].rect.y, width: disturbed[0].rect.width, height: disturbed[0].rect.height))
      let pRetile = planAction(scope: "all", screen: s1, targetAppName: nil, tileable: disturbed, gap: 0, snapshots: snaps, nowMs: t0 + 10_000)
      guard check(!pRetile.isRestore && pRetile.originals == p1.originals, "disturbed re-tile lost original bounds") else { return false }

      // 4) Past 12h TTL, snapshot expires and no longer restores.
      let pExpired = planAction(scope: "all", screen: s1, targetAppName: nil, tileable: jittered, gap: 0, snapshots: snaps, nowMs: t0 + snapshotTtlMs + 1)
      return check(!pExpired.isRestore, "expired snapshot should not restore")
    }

    // P10: Excessive gap fails safely and >10 window truncation reports exact extra count.
    prop("P10 oversized gap fails safely & >10 window truncation count is exact", trials: 300, seed: baseSeed ^ 10) { rng, _ in
      let s = ScreenInfo(id: "1", frame: Rect(x: 0, y: 0, width: 1200, height: 800), visible: Rect(x: 0, y: 30, width: 1200, height: 770))
      let total = rng.int(11...18)
      let wins = (1...total).map { i in WinInfo(id: "\(i)", pid: i, appName: "A", rect: Rect(x: 0, y: 30, width: 400, height: 400)) }
      let pCut = planAction(scope: "all", screen: s, targetAppName: nil, tileable: wins, gap: 0, snapshots: [:], nowMs: 1000)
      let pBigGap = planAction(scope: "all", screen: s, targetAppName: nil, tileable: wins, gap: 500, snapshots: [:], nowMs: 1000)
      return check(pCut.moves.count == maxWindows && pCut.extraCount == total - maxWindows, "truncation mismatch")
        && check(pBigGap.moves.isEmpty && pBigGap.errorHud != nil, "huge gap must fail safely")
    }

    // Boundary behavior checks for near-square displays and window-set changes.
    prop("C2/C3 boundary checks: near-square landscape transpose & snapshot invalidation on close", trials: 1, seed: baseSeed ^ 11) { _, _ in
      // C2: 1100x1000 is slightly landscape (W/H=1.1 < tileAspect=1.2), so layoutFor(2) transposes to [[1],[2]].
      let nearSquareLandscape = Rect(x: 0, y: 0, width: 1100, height: 1000)
      let g2 = layoutFor(2, area: nearSquareLandscape, gap: 0)
      let c2Confirmed = (g2 == [[1], [2]])

      // C3: Closing 1 of 3 tiled windows changes the window ID set and invalidates restore.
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
