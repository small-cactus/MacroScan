import Foundation
#if os(iOS)
  import UIKit
#endif

// Millimetres on the camera Z axis. A short-lived 80 x 60 sample holds
// calibrated depth for building the aligned server measurement grid and
// local inspection. Only the reduced grid is sent for estimation.
struct PortionMeter: Sendable {
  static let width = 80, height = 60
  let distances: [Float]
  // Width in pixels divided by horizontal focal length, independent of resolution.
  let horizontalSpan: Float
  var verticalSpan: Float? = nil

  // JPEG depth compression can spread an invalid pixel into neighbouring
  // readings. Suppress isolated spikes before computing the mass features.
  // Never fill a missing sample or expand coverage.
  func denoised() -> Self {
    let w = Self.width, h = Self.height
    guard distances.count == w * h else { return self }
    var filtered = distances
    var window = [Float]()
    window.reserveCapacity(9)
    for y in 0..<h {
      for x in 0..<w {
        let i = y * w + x
        guard (150...1200).contains(distances[i]) else { continue }
        window.removeAll(keepingCapacity: true)
        for v in max(0, y - 1)...min(h - 1, y + 1) {
          for u in max(0, x - 1)...min(w - 1, x + 1) {
            let sample = distances[v * w + u]
            if (150...1200).contains(sample) { window.append(sample) }
          }
        }
        if window.count >= 5 {
          window.sort()
          filtered[i] = window[window.count / 2]
        }
      }
    }
    return Self(distances: filtered, horizontalSpan: horizontalSpan, verticalSpan: verticalSpan)
  }

  struct HighResVolume: Codable, Equatable, Sendable {
    let areaCM2: Int
    let volAbove10mmCM3: Int
    let volAbove15mmCM3: Int
    let maxHeightMM: Int
  }

  private struct TabletopPlane {
    let a: Double
    let b: Double
    let c: Double
    let norm: Double
    let tiltDeg: Double
    let inlierRatio: Double
  }

  private static func solveInverseDepthPlane(_ pts: [(rx: Double, ry: Double, z: Double)], mask: [Bool]? = nil) -> (a: Double, b: Double, c: Double, norm: Double)? {
    var sXX = 0.0, sXY = 0.0, sX = 0.0, sYY = 0.0, sY = 0.0, s1 = 0.0
    var sXZ = 0.0, sYZ = 0.0, sZ = 0.0
    for i in 0..<pts.count {
      if let mask, !mask[i] { continue }
      let p = pts[i]
      let inv = 1.0 / p.z
      sXX += p.rx * p.rx; sXY += p.rx * p.ry; sX += p.rx
      sYY += p.ry * p.ry; sY += p.ry; s1 += 1.0
      sXZ += p.rx * inv; sYZ += p.ry * inv; sZ += inv
    }
    guard s1 >= 3 else { return nil }
    var m = [
      [sXX, sXY, sX, sXZ],
      [sXY, sYY, sY, sYZ],
      [sX,  sY,  s1, sZ],
    ]
    for col in 0..<3 {
      var piv = col
      for r in (col + 1)..<3 where abs(m[r][col]) > abs(m[piv][col]) { piv = r }
      if piv != col { m.swapAt(col, piv) }
      guard abs(m[col][col]) > 1e-12 else { return nil }
      for r in (col + 1)..<3 {
        let f = m[r][col] / m[col][col]
        for k in col..<4 { m[r][k] -= f * m[col][k] }
      }
    }
    let c = m[2][3] / m[2][2]
    let b = (m[1][3] - m[1][2] * c) / m[1][1]
    let a = (m[0][3] - m[0][1] * b - m[0][2] * c) / m[0][0]
    let norm = sqrt(a * a + b * b + c * c)
    guard a.isFinite, b.isFinite, c.isFinite, norm > 1e-9 else { return nil }
    return (a, b, c, norm)
  }

  /// Deterministic RANSAC + IRLS tabletop plane fitter that rejects restaurant floor/background drop-offs
  /// when a dish sits near the edge of a table.
  private func fitTabletopPlane(fx: Double, fy: Double, maxTiltDeg: Double = 52.0, minInlierRatio: Double = 0.45) -> TabletopPlane? {
    let w = Self.width, h = Self.height
    var border = [(rx: Double, ry: Double, z: Double)]()
    border.reserveCapacity(1400)
    let yMinB = h * 16 / 100, yMaxB = h * 84 / 100
    let xMinB = w * 16 / 100, xMaxB = w * 84 / 100
    for y in 0..<h {
      let inMidY = y >= yMinB && y < yMaxB
      let ry = (Double(y) + 0.5 - Double(h) * 0.5) / fy
      for x in 0..<w {
        if inMidY && x >= xMinB && x < xMaxB { continue }
        let z = Double(distances[y * w + x])
        if z.isFinite, (150.0...1200.0).contains(z) {
          border.append(((Double(x) + 0.5 - Double(w) * 0.5) / fx, ry, z))
        }
      }
    }
    guard border.count >= 40 else { return nil }

    var bestPlane: (a: Double, b: Double, c: Double, norm: Double)? = nil
    var bestInliers = 0
    var bestTilt = 90.0

    func evaluate(_ candidate: (a: Double, b: Double, c: Double, norm: Double)) {
      let tilt = acos(min(1.0, abs(candidate.c) / candidate.norm)) * 180.0 / .pi
      guard tilt <= maxTiltDeg else { return }
      var inl = 0
      for p in border {
        let hMM = (1.0 - (candidate.a * p.rx + candidate.b * p.ry + candidate.c) * p.z) / candidate.norm
        if hMM >= -14.0 && hMM <= 14.0 { inl += 1 }
      }
      if inl > bestInliers || (inl == bestInliers && tilt < bestTilt) {
        bestInliers = inl
        bestTilt = tilt
        bestPlane = candidate
      }
    }

    if let full = Self.solveInverseDepthPlane(border) {
      evaluate(full)
    }

    // 48 deterministic 3-point RANSAC hypotheses (handles 50%+ floor/background drop-off at table edges)
    var rng: UInt64 = 0x5EED_CAFE_1234_5678
    let n = border.count
    for _ in 0..<48 {
      rng = rng &* 6364136223846793005 &+ 1442695040888963407
      let i0 = Int((rng >> 33) % UInt64(n))
      rng = rng &* 6364136223846793005 &+ 1442695040888963407
      let i1 = Int((rng >> 33) % UInt64(n))
      rng = rng &* 6364136223846793005 &+ 1442695040888963407
      let i2 = Int((rng >> 33) % UInt64(n))
      if i0 == i1 || i1 == i2 || i0 == i2 { continue }
      if let cand = Self.solveInverseDepthPlane([border[i0], border[i1], border[i2]]) {
        evaluate(cand)
      }
    }

    guard var cur = bestPlane, bestInliers >= 24 else { return nil }

    // 4-step IRLS refinement locked to the winning tabletop consensus cluster
    var mask = [Bool](repeating: false, count: n)
    for _ in 0..<4 {
      var kept = 0
      for i in 0..<n {
        let p = border[i]
        let hMM = (1.0 - (cur.a * p.rx + cur.b * p.ry + cur.c) * p.z) / cur.norm
        let keep = hMM >= -16.0 && hMM <= 10.0
        mask[i] = keep
        if keep { kept += 1 }
      }
      guard kept >= 24, let refined = Self.solveInverseDepthPlane(border, mask: mask) else { break }
      cur = refined
    }

    let finalTilt = acos(min(1.0, abs(cur.c) / cur.norm)) * 180.0 / .pi
    guard finalTilt <= maxTiltDeg else { return nil }
    var finalInliers = 0
    for p in border {
      let hMM = (1.0 - (cur.a * p.rx + cur.b * p.ry + cur.c) * p.z) / cur.norm
      if abs(hMM) <= 14.0 { finalInliers += 1 }
    }
    let ratio = Double(finalInliers) / Double(n)
    guard finalInliers >= 28, ratio >= minInlierRatio else { return nil }
    return TabletopPlane(a: cur.a, b: cur.b, c: cur.c, norm: cur.norm, tiltDeg: finalTilt, inlierRatio: ratio)
  }

  /// Pure-physics 3D tabletop heightfield volume integration directly from the full 80×60 1mm calibrated depth frame.
  /// Fits an inverse-depth support plane (1/Z = a*rx + b*ry + c) via deterministic RANSAC + IRLS on outer border
  /// samples, projects raised 3D points onto orthonormal tabletop axes, and integrates volume above 10mm and 15mm.
  func tabletopVolume() -> HighResVolume? {
    let w = Self.width, h = Self.height
    guard distances.count == w * h, horizontalSpan.isFinite, (0.8...1.9).contains(horizontalSpan) else { return nil }
    let fx = Double(w) / Double(horizontalSpan)
    let fy = verticalSpan.map { Double(h) / Double($0) } ?? fx
    guard fx > 10, fy > 10 else { return nil }

    guard let plane = fitTabletopPlane(fx: fx, fy: fy, maxTiltDeg: 52.0, minInlierRatio: 0.50) else { return nil }
    let a = plane.a, b = plane.b, c = plane.c, norm = plane.norm

    let nx = -a / norm, ny = -b / norm, nz = -c / norm
    let ux0 = 1.0 - nx * nx, uy0 = -nx * ny, uz0 = -nx * nz
    let uLen = sqrt(ux0 * ux0 + uy0 * uy0 + uz0 * uz0)
    guard uLen > 1e-6 else { return nil }
    let ux = ux0 / uLen, uy = uy0 / uLen, uz = uz0 / uLen
    let vx = ny * uz - nz * uy
    let vy = nz * ux - nx * uz
    let vz = nx * uy - ny * ux

    var pts = [(u: Double, v: Double, h: Double)]()
    var zs = [Double]()
    var minU = Double.infinity, maxU = -Double.infinity
    var minV = Double.infinity, maxV = -Double.infinity
    var maxH = 0.0
    for y in 3..<(h - 3) {
      let ry = (Double(y) + 0.5 - Double(h) * 0.5) / fy
      for x in 4..<(w - 4) {
        let z = Double(distances[y * w + x])
        guard z.isFinite, (150.0...1200.0).contains(z) else { continue }
        let rx = (Double(x) + 0.5 - Double(w) * 0.5) / fx
        let hMM = (1.0 - (a * rx + b * ry + c) * z) / norm
        guard hMM >= 4.0, hMM <= 260.0 else { continue }
        let X = rx * z, Y = ry * z
        let u = X * ux + Y * uy + z * uz
        let v = X * vx + Y * vy + z * vz
        pts.append((u, v, hMM))
        zs.append(z)
        if u < minU { minU = u }; if u > maxU { maxU = u }
        if v < minV { minV = v }; if v > maxV { maxV = v }
        if hMM > maxH { maxH = hMM }
      }
    }
    guard pts.count >= 12 else { return nil }
    zs.sort()
    let medZ = zs[zs.count / 2]
    let cellMM = max(5.0, (medZ / fx) * 1.15)
    let gw = min(160, Int(floor((maxU - minU) / cellMM)) + 1)
    let gh = min(160, Int(floor((maxV - minV) / cellMM)) + 1)
    guard gw > 0, gh > 0 else { return nil }
    var grid = [Double](repeating: 0, count: gw * gh)
    for p in pts {
      let gx = min(gw - 1, max(0, Int(floor((p.u - minU) / cellMM))))
      let gy = min(gh - 1, max(0, Int(floor((p.v - minV) / cellMM))))
      let idx = gy * gw + gx
      if p.h > grid[idx] { grid[idx] = p.h }
    }
    let cellCM2 = (cellMM / 10.0) * (cellMM / 10.0)
    var area = 0.0, vol10 = 0.0, vol15 = 0.0
    for hm in grid where hm >= 4.0 {
      area += cellCM2
      if hm > 10.0 { vol10 += ((hm - 10.0) / 10.0) * cellCM2 }
      if hm > 15.0 { vol15 += ((hm - 15.0) / 10.0) * cellCM2 }
    }
    guard vol10 >= 10.0, vol10 <= 2400.0, maxH <= 180.0 else { return nil }
    return HighResVolume(
      areaCM2: Int(area.rounded()),
      volAbove10mmCM3: Int(vol10.rounded()),
      volAbove15mmCM3: Int(vol15.rounded()),
      maxHeightMM: Int(maxH.rounded())
    )
  }

  /// Full 3D geometry bundle for on-device MacroNet-2026 CoreML inference (matches PyTorch training bit-for-bit):
  /// - `geo6`: 6 x 64 x 64 planar tensor `[h_mm/100, log(dA/25), nx, ny, nz, fg_mask]` aligned to the upright photo.
  /// - `rawPhys9`: 9 physical scalars `[log1p(v0), log1p(v10), log1p(v15), log1p(vRay10), log1p(vRay15), log1p(area), hmax/100, hp90/100, tilt/90]`.
  struct NeuralGeometry: Sendable {
    let geo6: [Float]      // 6 * 64 * 64
    let rawPhys9: [Float]  // 9
    let hm64: [Float]      // 64 * 64 upright height above tabletop (mm)
    let da64: [Float]      // 64 * 64 upright pixel area (mm^2)
  }

  func neuralGeometry(orientation: Int = 1, hiResWidth: Int? = nil, hiResHeight: Int? = nil, hiResDistancesMM: [Float]? = nil) -> NeuralGeometry? {
    let w = Self.width, h = Self.height
    guard distances.count == w * h, horizontalSpan.isFinite, (0.8...1.9).contains(horizontalSpan) else { return nil }
    let fx = Double(w) / Double(horizontalSpan)
    let fy = verticalSpan.map { Double(h) / Double($0) } ?? fx
    guard fx > 10, fy > 10 else { return nil }

    guard let plane = fitTabletopPlane(fx: fx, fy: fy, maxTiltDeg: 50.0, minInlierRatio: 0.45) else { return nil }
    let a = plane.a, b = plane.b, c = plane.c, norm = plane.norm
    let tiltDeg = plane.tiltDeg

    // Per-pixel height above table (mm) & physical cell area (mm^2) in sensor space
    var hSensor = [Float](repeating: 0, count: w * h)
    var daSensor = [Float](repeating: 25.0, count: w * h)
    var vRay10 = 0.0, vRay15 = 0.0

    let nxP = -a / norm, nyP = -b / norm, nzP = -c / norm
    let ux0 = 1.0 - nxP * nxP, uy0 = -nxP * nyP, uz0 = -nxP * nzP
    let uLen = sqrt(ux0 * ux0 + uy0 * uy0 + uz0 * uz0)
    guard uLen > 1e-6 else { return nil }
    let ux = ux0 / uLen, uy = uy0 / uLen, uz = uz0 / uLen
    let vx = nyP * uz - nzP * uy
    let vy = nzP * ux - nxP * uz
    let vz = nxP * uy - nyP * ux

    var pts = [(u: Double, v: Double, h: Double)]()
    var zs = [Double]()
    var hsRaised = [Double]()
    var minU = Double.infinity, maxU = -Double.infinity
    var minV = Double.infinity, maxV = -Double.infinity

    for y in 0..<h {
      let ry = (Double(y) + 0.5 - Double(h) * 0.5) / fy
      let inY = y >= 3 && y < h - 3
      for x in 0..<w {
        let idx = y * w + x
        let z = Double(distances[idx])
        guard z.isFinite, (150.0...1200.0).contains(z) else { continue }
        let rx = (Double(x) + 0.5 - Double(w) * 0.5) / fx
        let hMM = min(250.0, max(0.0, (1.0 - (a * rx + b * ry + c) * z) / norm))
        let daMM2 = (z / fx) * (z / fy)
        hSensor[idx] = Float(hMM)
        daSensor[idx] = Float(max(1.0, daMM2))
        if inY && x >= 4 && x < w - 4 {
          let daCM2 = daMM2 / 100.0
          if hMM > 10.0 { vRay10 += ((hMM - 10.0) / 10.0) * daCM2 }
          if hMM > 15.0 { vRay15 += ((hMM - 15.0) / 10.0) * daCM2 }
          if hMM >= 4.0 {
            let X = rx * z, Y = ry * z
            let u = X * ux + Y * uy + z * uz
            let v = X * vx + Y * vy + z * vz
            pts.append((u, v, hMM))
            zs.append(z)
            hsRaised.append(hMM)
            if u < minU { minU = u }; if u > maxU { maxU = u }
            if v < minV { minV = v }; if v > maxV { maxV = v }
          }
        }
      }
    }

    var v0 = 0.0, v10 = 0.0, v15 = 0.0, area = 0.0
    var hmaxMM = 0.0, hp90MM = 0.0
    if pts.count >= 4 {
      zs.sort()
      hsRaised.sort()
      hmaxMM = hsRaised.last ?? 0.0
      hp90MM = hsRaised[min(hsRaised.count - 1, Int(Double(hsRaised.count) * 0.90))]
      let medZ = zs[zs.count / 2]
      let cellMM = max(6.0, (medZ / fx) * 1.15)
      let gw = min(200, Int(floor((maxU - minU) / cellMM)) + 1)
      let gh = min(200, Int(floor((maxV - minV) / cellMM)) + 1)
      if gw > 0 && gh > 0 {
        var grid = [Double](repeating: 0, count: gw * gh)
        for p in pts {
          let gx = min(gw - 1, max(0, Int(floor((p.u - minU) / cellMM))))
          let gy = min(gh - 1, max(0, Int(floor((p.v - minV) / cellMM))))
          let gIdx = gy * gw + gx
          if p.h > grid[gIdx] { grid[gIdx] = p.h }
        }
        let cellCM2 = (cellMM / 10.0) * (cellMM / 10.0)
        for hm in grid where hm >= 4.0 {
          area += cellCM2
          v0 += (hm / 10.0) * cellCM2
          if hm > 10.0 { v10 += ((hm - 10.0) / 10.0) * cellCM2 }
          if hm > 15.0 { v15 += ((hm - 15.0) / 10.0) * cellCM2 }
        }
      }
    }
    // Allow small flat items (e.g., 30-50g single ingredient on a cutting board) and scenes with
    // nearby non-food clutter: CalorieMap2026 v4 + multi-plane container gating isolates
    // only the food pixels cleanly without rejecting valid LiDAR depth maps.
    guard v0 >= 1.5 || vRay10 >= 1.5 else { return nil }

    // Prefer native 256×192 / 240×180 high-resolution LiDAR map when available (10.2× more samples ->
    // razor-sharp silhouettes on small 30-50g items like garlic cloves and far lower sensor noise).
    let useHiRes: Bool
    if let hw = hiResWidth, let hh = hiResHeight, let hd = hiResDistancesMM,
       hw >= w, hh >= h, hd.count == hw * hh {
      useHiRes = true
    } else {
      useHiRes = false
    }

    let gridW: Int
    let gridH: Int
    let hGrid: [Float]
    let daGrid: [Float]
    if useHiRes, let hw = hiResWidth, let hh = hiResHeight, let hd = hiResDistancesMM {
      let fxHi = Double(hw) / Double(horizontalSpan)
      let fyHi = verticalSpan.map { Double(hh) / Double($0) } ?? fxHi
      var hHi = [Float](repeating: 0, count: hw * hh)
      var daHi = [Float](repeating: 25.0, count: hw * hh)
      for y in 0..<hh {
        let ry = (Double(y) + 0.5 - Double(hh) * 0.5) / fyHi
        for x in 0..<hw {
          let idx = y * hw + x
          let z = Double(hd[idx])
          guard z.isFinite, (150.0...1200.0).contains(z) else { continue }
          let rx = (Double(x) + 0.5 - Double(hw) * 0.5) / fxHi
          let hMM = min(250.0, max(0.0, (1.0 - (a * rx + b * ry + c) * z) / norm))
          // Preserve exact 80×60-equivalent cell area (mm^2) so downstream 64×64 volume integrals stay invariant!
          let daMM2 = (z / fx) * (z / fy)
          hHi[idx] = Float(hMM)
          daHi[idx] = Float(max(1.0, daMM2))
        }
      }
      gridW = hw
      gridH = hh
      hGrid = hHi
      daGrid = daHi
    } else {
      gridW = w
      gridH = h
      hGrid = hSensor
      daGrid = daSensor
    }

    guard let oH = CameraSample.orientGrid(width: gridW, height: gridH, values: hGrid, orientation: orientation),
          let oDA = CameraSample.orientGrid(width: gridW, height: gridH, values: daGrid, orientation: orientation) else {
      return nil
    }
    let S = 64
    var hm64 = [Float](repeating: 0, count: S * S)
    var da64 = [Float](repeating: 25.0, count: S * S)
    let srcW = oH.width, srcH = oH.height
    if useHiRes && srcW >= S * 2 && srcH >= S * 2 {
      // Exact area-average box filter from 256×192 -> 64×64 (~12 LiDAR samples per cell!)
      for y in 0..<S {
        let y0 = (y * srcH) / S
        let y1 = max(y0 + 1, ((y + 1) * srcH) / S)
        for x in 0..<S {
          let x0 = (x * srcW) / S
          let x1 = max(x0 + 1, ((x + 1) * srcW) / S)
          var sumH: Float = 0, sumD: Float = 0, cnt: Float = 0
          for sy in y0..<y1 {
            let row = sy * srcW
            for sx in x0..<x1 {
              let idx = row + sx
              sumH += oH.distancesMM[idx]
              sumD += oDA.distancesMM[idx]
              cnt += 1
            }
          }
          hm64[y * S + x] = cnt > 0 ? sumH / cnt : 0
          da64[y * S + x] = max(1.0, cnt > 0 ? sumD / cnt : 25.0)
        }
      }
    } else {
      for y in 0..<S {
        let fySrc = (Float(y) + 0.5) * Float(srcH) / Float(S) - 0.5
        let y0 = max(0, min(srcH - 1, Int(floor(fySrc))))
        let y1 = min(srcH - 1, y0 + 1)
        let wy = max(0, min(1, fySrc - Float(y0)))
        for x in 0..<S {
          let fxSrc = (Float(x) + 0.5) * Float(srcW) / Float(S) - 0.5
          let x0 = max(0, min(srcW - 1, Int(floor(fxSrc))))
          let x1 = min(srcW - 1, x0 + 1)
          let wx = max(0, min(1, fxSrc - Float(x0)))
          let i00 = y0 * srcW + x0, i10 = y0 * srcW + x1
          let i01 = y1 * srcW + x0, i11 = y1 * srcW + x1
          let topH = oH.distancesMM[i00] * (1 - wx) + oH.distancesMM[i10] * wx
          let botH = oH.distancesMM[i01] * (1 - wx) + oH.distancesMM[i11] * wx
          hm64[y * S + x] = topH * (1 - wy) + botH * wy
          let topD = oDA.distancesMM[i00] * (1 - wx) + oDA.distancesMM[i10] * wx
          let botD = oDA.distancesMM[i01] * (1 - wx) + oDA.distancesMM[i11] * wx
          da64[y * S + x] = max(1.0, topD * (1 - wy) + botD * wy)
        }
      }
    }

    // Build 6-channel geometry tensor: [h_ch, a_ch, nx, ny, nz, fg_mask]
    let planeSize = S * S
    var geo6 = [Float](repeating: 0, count: 6 * planeSize)
    let swapped = orientation >= 5
    let scaleX: Float = (swapped ? Float(h) : Float(w)) / Float(S)
    let scaleY: Float = (swapped ? Float(w) : Float(h)) / Float(S)
    for y in 0..<S {
      let ym = max(0, y - 1), yp = min(S - 1, y + 1)
      for x in 0..<S {
        let xm = max(0, x - 1), xp = min(S - 1, x + 1)
        let idx = y * S + x
        let hmVal = hm64[idx]
        let daVal = max(1.0, da64[idx])
        let px = sqrt(daVal) * scaleX
        let py = sqrt(daVal) * scaleY
        let dx = min(4.0, max(-4.0, (hm64[y * S + xp] - hm64[y * S + xm]) / (2.0 * px + 1e-4)))
        let dy = min(4.0, max(-4.0, (hm64[yp * S + x] - hm64[ym * S + x]) / (2.0 * py + 1e-4)))
        let inv = 1.0 / sqrt(dx * dx + dy * dy + 1.0)
        geo6[0 * planeSize + idx] = min(2.5, max(0.0, hmVal / 100.0))
        geo6[1 * planeSize + idx] = min(2.5, max(-2.5, log(daVal / 25.0)))
        geo6[2 * planeSize + idx] = -dx * inv
        geo6[3 * planeSize + idx] = -dy * inv
        geo6[4 * planeSize + idx] = inv
        geo6[5 * planeSize + idx] = hmVal > 0.5 ? 1.0 : 0.0
      }
    }

    let rawPhys9: [Float] = [
      Float(log1p(max(0.0, v0))),
      Float(log1p(max(0.0, v10))),
      Float(log1p(max(0.0, v15))),
      Float(log1p(max(0.0, vRay10))),
      Float(log1p(max(0.0, vRay15))),
      Float(log1p(max(0.0, area))),
      Float(hmaxMM / 100.0),
      Float(hp90MM / 100.0),
      Float(tiltDeg / 90.0),
    ]
    return NeuralGeometry(geo6: geo6, rawPhys9: rawPhys9, hm64: hm64, da64: da64)
  }

  struct SurfaceStats: Sendable, Equatable {
    let validCount: Int
    let totalCount: Int
    let minMM: Float?
    let medianMM: Float?
    let maxMM: Float?
    let pitchMM: Float?
    let tiltDegrees: Double?
    let baseMM: Float?
    let reliefMM: Float?

    var coveragePercent: Int {
      guard totalCount > 0 else { return 0 }
      return Int((Double(validCount) / Double(totalCount) * 100).rounded())
    }
  }

  /// Pure physical summary of the calibrated depth map for visual inspection.
  func surfaceStats() -> SurfaceStats {
    let w = Self.width, h = Self.height, total = w * h
    guard distances.count == total, horizontalSpan.isFinite, horizontalSpan > 0 else {
      return SurfaceStats(validCount: 0, totalCount: total, minMM: nil, medianMM: nil,
                          maxMM: nil, pitchMM: nil, tiltDegrees: nil, baseMM: nil, reliefMM: nil)
    }
    var valid = [Float]()
    var edge = [[Float]](repeating: [], count: 4)
    for y in 0..<h {
      for x in 0..<w {
        let z = distances[y * w + x]
        guard z.isFinite, (150...1500).contains(z) else { continue }
        valid.append(z)
        if x < 14 { edge[0].append(z) }
        if x >= w - 14 { edge[1].append(z) }
        if y < 8 { edge[2].append(z) }
        if y >= h - 8 { edge[3].append(z) }
      }
    }
    let sortedValid = valid.sorted()
    let minMM = sortedValid.first
    let medianMM = sortedValid.isEmpty ? nil : sortedValid[sortedValid.count / 2]
    let maxMM = sortedValid.last
    let pitch = medianMM.map { $0 * horizontalSpan / Float(w) }
    var tiltDegrees: Double? = nil
    var baseMM: Float? = nil
    var reliefMM: Float? = nil
    if edge.allSatisfy({ $0.count >= 40 }), let pitch, pitch > 0 {
      let support = edge.map { $0.sorted()[$0.count * 9 / 10] }
      let dx = (support[1] - support[0]) / Float(w - 14)
      let dy = (support[3] - support[2]) / Float(h - 8)
      let tilt = hypot(dx, dy)
      tiltDegrees = atan(Double(tilt / pitch)) * 180 / .pi
      var center = [Float]()
      for y in 0..<h {
        for x in 0..<w {
          let u = Float(x) - 39.5
          let v = Float(y) - 29.5
          guard hypot(u, v) * pitch <= 140 else { continue }
          let z = distances[y * w + x]
          if z.isFinite, (150...1500).contains(z) {
            center.append(z - dx * u - dy * v)
          }
        }
      }
      if center.count >= 40 {
        center.sort()
        let base = center[center.count * 95 / 100]
        baseMM = base
        reliefMM = max(0, base - center[center.count / 50])
      }
    }
    return SurfaceStats(validCount: valid.count, totalCount: total, minMM: minMM, medianMM: medianMM,
                        maxMM: maxMM, pitchMM: pitch, tiltDegrees: tiltDegrees, baseMM: baseMM, reliefMM: reliefMM)
  }
}

#if os(iOS)
  import AVFoundation

  extension PortionMeter {
    struct HighResFrame: Sendable {
      let width: Int
      let height: Int
      let distancesMM: [Float]
    }

    static func principalOffset(from depth: AVDepthData?) -> (dx: Double, dy: Double)? {
      guard let calibration = depth?.cameraCalibrationData else { return nil }
      let ref = calibration.intrinsicMatrixReferenceDimensions
      guard ref.width > 0, ref.height > 0 else { return nil }
      let p = calibration.intrinsicMatrix.columns.2
      return (Double(p.x) / ref.width - 0.5, Double(p.y) / ref.height - 0.5)
    }

    /// Captures a 3× higher-resolution (up to 240×180) center-aligned depth map from the same
    /// AVDepthData frame for TestFlight visual inspection. Never persisted or transmitted.
    static func highRes(from depth: AVDepthData?) -> HighResFrame? {
      guard let depth, depth.depthDataAccuracy == .absolute, depth.depthDataQuality == .high else { return nil }
      let frame: CVPixelBuffer
      if depth.depthDataType == kCVPixelFormatType_DepthFloat32 {
        frame = depth.depthDataMap
      } else {
        guard depth.availableDepthDataTypes.contains(kCVPixelFormatType_DepthFloat32) else { return nil }
        frame = depth.converting(toDepthDataType: kCVPixelFormatType_DepthFloat32).depthDataMap
      }
      let w = CVPixelBufferGetWidth(frame)
      let h = CVPixelBufferGetHeight(frame)
      guard w >= width, h >= height, abs(Float(w) / Float(h) - 4 / 3) < 0.05,
            CVPixelBufferGetPixelFormatType(frame) == kCVPixelFormatType_DepthFloat32,
            CVPixelBufferLockBaseAddress(frame, .readOnly) == kCVReturnSuccess
      else { return nil }
      defer { CVPixelBufferUnlockBaseAddress(frame, .readOnly) }
      guard let base = CVPixelBufferGetBaseAddress(frame) else { return nil }
      let stride = CVPixelBufferGetBytesPerRow(frame)
      let outW = min(w, 240)
      let outH = min(h, 180)
      var distances = [Float]()
      distances.reserveCapacity(outW * outH)
      for y in 0..<outH {
        let row = base.advanced(by: ((2 * y + 1) * h / (2 * outH)) * stride).assumingMemoryBound(to: Float.self)
        for x in 0..<outW {
          distances.append(row[(2 * x + 1) * w / (2 * outW)] * 1000)
        }
      }
      return HighResFrame(width: outW, height: outH, distancesMM: distances)
    }

    // The depth frame belongs to this exact still. Don't substitute whichever
    // preview frame happened to arrive most recently.
    static func from(_ depth: AVDepthData?) -> Self? {
      guard let depth, depth.depthDataAccuracy == .absolute, depth.depthDataQuality == .high,
        let calibration = depth.cameraCalibrationData
      else { return nil }
      let reference = calibration.intrinsicMatrixReferenceDimensions
      let focal = calibration.intrinsicMatrix.columns.0.x
      let span = Float(reference.width) / focal
      guard span.isFinite, (0.8...1.9).contains(span) else { return nil }
      let frame: CVPixelBuffer
      if depth.depthDataType == kCVPixelFormatType_DepthFloat32 {
        frame = depth.depthDataMap
      } else {
        guard depth.availableDepthDataTypes.contains(kCVPixelFormatType_DepthFloat32) else { return nil }
        frame = depth.converting(toDepthDataType: kCVPixelFormatType_DepthFloat32).depthDataMap
      }
      let w = CVPixelBufferGetWidth(frame)
      let h = CVPixelBufferGetHeight(frame)
      guard w >= width, h >= height, abs(Float(w) / Float(h) - 4 / 3) < 0.05,
        CVPixelBufferGetPixelFormatType(frame) == kCVPixelFormatType_DepthFloat32,
        CVPixelBufferLockBaseAddress(frame, .readOnly) == kCVReturnSuccess
      else { return nil }
      defer { CVPixelBufferUnlockBaseAddress(frame, .readOnly) }
      guard let base = CVPixelBufferGetBaseAddress(frame) else { return nil }
      let stride = CVPixelBufferGetBytesPerRow(frame)
      var distances = [Float]()
      distances.reserveCapacity(width * height)
      for y in 0..<height {
        let row = base.advanced(by: ((2 * y + 1) * h / (2 * height)) * stride).assumingMemoryBound(
          to: Float.self)
        for x in 0..<width {
          distances.append(row[(2 * x + 1) * w / (2 * width)] * 1000)
        }
      }
      return Self(distances: distances, horizontalSpan: span,
                  verticalSpan: Float(reference.height) / calibration.intrinsicMatrix.columns.1.y)
    }
  }
#endif

// Keep only rounded optical measurements from the same capture. No EXIF
// dictionaries, device information or GPS are stored on the scan job.
import ImageIO

struct CameraSample: Sendable {
  struct Optics: Codable, Equatable, Sendable {
    var focalMM: Double?
    var equivalent35MM: Int?
    var aperture: Double?
    var exposureMS: Double?
    var iso: Int?
    var flash: Bool?

    var hasAnyValue: Bool {
      focalMM != nil || equivalent35MM != nil || aperture != nil || exposureMS != nil || iso != nil || flash != nil
    }
  }

  struct Grid: Codable, Equatable, Sendable {
    let columns: Int
    let rows: Int
    // Effective focal lengths in grid cells on the upright photo.
    let fx: Double
    let fy: Double
    // Median optical-axis depth, quantized to 5 mm. Zero means missing.
    let zMM: [Int]

    var validCellCount: Int { zMM.filter { $0 > 0 }.count }

    var fovDegreesXY: (x: Int, y: Int) {
      let fovX = Int(((360 * atan(Double(columns) / (2 * fx))) / .pi).rounded())
      let fovY = Int(((360 * atan(Double(rows) / (2 * fy))) / .pi).rounded())
      return (fovX, fovY)
    }
  }

  struct NeuralPrior: Codable, Equatable, Sendable {
    let grams: Double
    let calories: Double
    let sigma: Double
    let source: String // "rgbd" or "rgb"
    var sigmaGrams: Double? = nil
    var maskedFoodVolumeCM3: Int? = nil
    var proteinGrams: Double? = nil
    var carbsGrams: Double? = nil
    var fatGrams: Double? = nil
  }

  struct Evidence: Codable, Equatable, Sendable {
    let optics: Optics
    let depth: Grid?
    let layers: [String]?
    var highResVolume: PortionMeter.HighResVolume? = nil
    var neuralPrior: NeuralPrior? = nil
  }

  enum CaptureOrigin: String, Sendable, Equatable {
    case lidarCamera
    case dualCameraStereo
    case galleryAbsolute
    case galleryRelative
    case none
  }

  let depth: PortionMeter?
  private var layers: [String]?
  private let orientation: Int?
  private let optics: Optics
  var captureOrigin: CaptureOrigin = .none
  var depthDiagnosticNote: String? = nil
  #if os(iOS)
  var hiResDepth: PortionMeter.HighResFrame? = nil
  var rawDebugCapture: DebugRawCapture? = nil
  var arArchive: ARScanFrame? = nil
  #endif
  var principalPointOffset: (dx: Double, dy: Double)? = nil

  var rawOptics: Optics { optics }
  var rawLayers: [String]? { layers }
  var exifOrientation: Int? { orientation }

  init(metadata: [String: Any], depth: PortionMeter?,
       layers: [String]? = nil,
       captureOrigin: CaptureOrigin = .none, depthDiagnosticNote: String? = nil,
       principalPointOffset: (dx: Double, dy: Double)? = nil) {
    self.depth = depth
    self.layers = layers
    self.captureOrigin = captureOrigin == .none && depth != nil ? .lidarCamera : captureOrigin
    self.depthDiagnosticNote = depthDiagnosticNote
    self.principalPointOffset = principalPointOffset
    orientation = (metadata[kCGImagePropertyOrientation as String] as? NSNumber)?.intValue
    let exif = metadata[kCGImagePropertyExifDictionary as String] as? [String: Any] ?? [:]
    func rounded(_ raw: Any?, _ range: ClosedRange<Double>, multiplier: Double = 1) -> Double? {
      guard let number = raw as? NSNumber else { return nil }
      let value = number.doubleValue * multiplier
      guard value.isFinite, range.contains(value) else { return nil }
      return (value * 10).rounded() / 10
    }
    let iso = (exif[kCGImagePropertyExifISOSpeedRatings as String] as? [NSNumber])?.first
    let flash = (exif[kCGImagePropertyExifFlash as String] as? NSNumber)?.intValue
    // Some cameras store APEX values instead of FNumber and ExposureTime.
    func apex(_ key: CFString, scale: Double) -> NSNumber? {
      guard let v = exif[key as String] as? NSNumber, (-32...32).contains(v.doubleValue) else { return nil }
      return NSNumber(value: exp2(v.doubleValue * scale))
    }
    optics = Optics(
      focalMM: rounded(exif[kCGImagePropertyExifFocalLength as String], 0.5...100),
      equivalent35MM: rounded(exif[kCGImagePropertyExifFocalLenIn35mmFilm as String], 8...600).map { Int($0.rounded()) },
      aperture: rounded(exif[kCGImagePropertyExifFNumber as String], 0.5...32)
        ?? rounded(apex(kCGImagePropertyExifApertureValue, scale: 0.5), 0.5...32),
      exposureMS: rounded(exif[kCGImagePropertyExifExposureTime as String], 0.1...2000, multiplier: 1000)
        ?? rounded(apex(kCGImagePropertyExifShutterSpeedValue, scale: -1), 0.1...2000, multiplier: 1000),
      iso: rounded(iso ?? exif[kCGImagePropertyExifISOSpeed as String], 10...51200).map { Int($0.rounded()) },
      flash: flash.flatMap { (0...127).contains($0) ? ($0 & 1 != 0) : nil }
    )
  }

  func scanEvidence(aspect: Double, detailed: Bool) -> Evidence? {
    if detailed { return evidence(aspect: aspect) }
    if let grid = alignedGrid(aspect: aspect) {
      return Evidence(optics: Optics(), depth: grid, layers: nil, highResVolume: depth?.tabletopVolume())
    }
    guard let layers else { return nil }
    return Evidence(optics: Optics(), depth: nil, layers: layers)
  }

  func evidence(aspect: Double) -> Evidence {
    let grid = alignedGrid(aspect: aspect)
    return Evidence(optics: optics, depth: grid, layers: layers, highResVolume: grid != nil ? depth?.tabletopVolume() : nil)
  }

  func alignedGridDiagnostics(aspect: Double) -> (grid: Grid?, reason: String?) {
    guard let depth else { return (nil, depthDiagnosticNote ?? "No absolute depth frame") }
    guard let orientation, (1...8).contains(orientation) else {
      return (nil, "Missing or invalid EXIF orientation")
    }
    guard depth.distances.count == 80 * 60, (0.8...1.9).contains(depth.horizontalSpan) else {
      return (nil, "Depth frame dimensions or focal span invalid")
    }
    let swapped = orientation >= 5
    let w = swapped ? 12 : 16, h = swapped ? 16 : 12
    guard abs(aspect - Double(w) / Double(h)) < 0.01 else {
      return (nil, String(format: "Aspect mismatch (photo %.2f vs grid %.2f)", aspect, Double(w) / Double(h)))
    }
    let rawX = 16 / Double(depth.horizontalSpan)
    let rawY = depth.verticalSpan.map { 12 / Double($0) } ?? rawX
    guard (8...21).contains(rawX), (8...21).contains(rawY), abs(rawX - rawY) < 1 else {
      return (nil, String(format: "Focal length out of bounds (fx=%.1f, fy=%.1f)", rawX, rawY))
    }
    if let grid = alignedGrid(aspect: aspect) {
      return (grid, nil)
    }
    return (nil, "Fewer than 135 of 192 grid cells had valid depth")
  }

  /// Applies the exact TIFF/EXIF orientation transform (`1...8`) to any row-major
  /// sensor-space grid so every cell aligns pixel-for-pixel with `kCGImageSourceCreateThumbnailWithTransform`.
  static func orientGrid(width inW: Int, height inH: Int, values: [Float], orientation: Int) -> (width: Int, height: Int, distancesMM: [Float])? {
    guard inW > 0, inH > 0, values.count == inW * inH else { return nil }
    let orient = (1...8).contains(orientation) ? orientation : 1
    let swapped = orient >= 5
    let outW = swapped ? inH : inW
    let outH = swapped ? inW : inH
    var output = [Float](repeating: 0, count: outW * outH)
    for y in 0..<inH {
      for x in 0..<inW {
        let cell: (Int, Int)
        switch orient {
        case 2: cell = (inW - 1 - x, y)
        case 3: cell = (inW - 1 - x, inH - 1 - y)
        case 4: cell = (x, inH - 1 - y)
        case 5: cell = (y, x)
        case 6: cell = (inH - 1 - y, x)
        case 7: cell = (inH - 1 - y, inW - 1 - x)
        case 8: cell = (y, inW - 1 - x)
        default: cell = (x, y)
        }
        output[cell.1 * outW + cell.0] = values[y * inW + x]
      }
    }
    return (outW, outH, output)
  }

  /// Upright 80×60 (or 60×80 when portrait-oriented) depth buffer in millimetres,
  /// aligned identically to the decoded photo and `alignedGrid(aspect:)`.
  func uprightDepthMap() -> (width: Int, height: Int, distancesMM: [Float])? {
    guard let depth, depth.distances.count == 80 * 60 else { return nil }
    return Self.orientGrid(width: 80, height: 60, values: depth.distances, orientation: orientation ?? 1)
  }

  #if os(iOS)
  /// Upright high-resolution LiDAR depth buffer (up to 240×180 or 180×240) when captured for TestFlight debug.
  func uprightHiResDepthMap() -> (width: Int, height: Int, distancesMM: [Float])? {
    guard let hi = hiResDepth else { return nil }
    return Self.orientGrid(width: hi.width, height: hi.height, values: hi.distancesMM, orientation: orientation ?? 1)
  }
  #endif

  private func alignedGrid(aspect: Double) -> Grid? {
    guard let depth, let orientation, (1...8).contains(orientation),
      depth.distances.count == 80 * 60,
      (0.8...1.9).contains(depth.horizontalSpan)
    else { return nil }
    let swapped = orientation >= 5
    let w = swapped ? 12 : 16, h = swapped ? 16 : 12
    // ImageIO applies the orientation tag to the JPEG thumbnail. Apply
    // the same transform to the native sensor grid or discard it.
    guard abs(aspect - Double(w) / Double(h)) < 0.01 else { return nil }
    let rawX = 16 / Double(depth.horizontalSpan)
    let rawY = depth.verticalSpan.map { 12 / Double($0) } ?? rawX
    guard (8...21).contains(rawX), (8...21).contains(rawY), abs(rawX - rawY) < 1 else { return nil }
    var values = [Int](repeating: 0, count: w * h)
    for y in 0..<12 {
      for x in 0..<16 {
        var readings = [Float]()
        for v in 0..<5 {
          let start = (5 * y + v) * 80 + 5 * x
          for z in depth.distances[start..<(start + 5)] where z.isFinite && (150...1200).contains(z) {
            readings.append(z)
          }
        }
        guard readings.count >= 15 else { continue }
        let cell: (Int, Int)
        switch orientation {
        case 2: cell = (15 - x, y)
        case 3: cell = (15 - x, 11 - y)
        case 4: cell = (x, 11 - y)
        case 5: cell = (y, x)
        case 6: cell = (11 - y, x)
        case 7: cell = (11 - y, 15 - x)
        case 8: cell = (y, 15 - x)
        default: cell = (x, y)
        }
        let median = readings.sorted()[readings.count / 2]
        values[cell.1 * w + cell.0] = Int((median / 5).rounded()) * 5
      }
    }
    guard values.filter({ $0 > 0 }).count >= 135 else { return nil }
    let fx = ((swapped ? rawY : rawX) * 100).rounded() / 100
    let fy = ((swapped ? rawX : rawY) * 100).rounded() / 100
    return Grid(columns: w, rows: h, fx: fx, fy: fy, zMM: values)
  }
}

#if os(iOS)
extension CameraSample {
  // Always inspect the exact representation Photos supplied. Fetching an older
  // original separately can pair an edited crop with a different depth map.
  static func imported(source: CGImageSource, index: Int, aspect: Double) -> CameraSample? {
    guard let tags = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [String: Any] else { return nil }
    let opticsOnly = CameraSample(metadata: tags, depth: nil)
    guard let orientation = opticsOnly.orientation, (1...8).contains(orientation),
          let width = tags[kCGImagePropertyPixelWidth as String] as? Int,
          let height = tags[kCGImagePropertyPixelHeight as String] as? Int,
          width > 0, height > 0 else { return opticsOnly }
    let rawAspect = Double(width) / Double(height)
    guard abs(aspect - (orientation >= 5 ? 1 / rawAspect : rawAspect)) < 0.01 else { return opticsOnly }

    var fallback = opticsOnly
    fallback.depthDiagnosticNote = "No embedded depth data in photo"
    var foundAux = false
    for type in [kCGImageAuxiliaryDataTypeDepth, kCGImageAuxiliaryDataTypeDisparity] {
      guard let aux = CGImageSourceCopyAuxiliaryDataInfoAtIndex(source, index, type) as? [AnyHashable: Any] else { continue }
      foundAux = true
      guard let layout = aux[kCGImageAuxiliaryDataInfoDataDescription] as? [String: Any],
            let w = layout["Width"] as? Int, let h = layout["Height"] as? Int,
            (64...8192).contains(w), (64...8192).contains(h), w * h <= 16_777_216,
            abs(Double(w) / Double(h) - rawAspect) < 0.01,
            let format = layout["PixelFormat"] as? UInt32,
            let sampleSize = bytesPerSample(format),
            let stride = layout["BytesPerRow"] as? Int, (w * sampleSize...65536).contains(stride),
            let bytes = aux[kCGImageAuxiliaryDataInfoData] as? Data, bytes.count == stride * h,
            (layout["Orientation"] as? Int ?? orientation) == orientation,
            let map = try? AVDepthData(fromDictionaryRepresentation: aux),
            map.depthDataQuality == .high else {
        fallback.depthDiagnosticNote = "Embedded depth map rejected (quality or geometry mismatch)"
        continue
      }
      if map.depthDataAccuracy == .absolute {
        guard let calibration = map.cameraCalibrationData else {
          fallback.depthDiagnosticNote = "Absolute depth missing camera calibration"
          continue
        }
        let reference = calibration.intrinsicMatrixReferenceDimensions
        let principal = calibration.intrinsicMatrix.columns.2
        guard abs(reference.width / reference.height - rawAspect) < 0.01,
              abs(Double(principal.x) / reference.width - 0.5) <= 0.05,
              abs(Double(principal.y) / reference.height - 0.5) <= 0.05 else {
          fallback.depthDiagnosticNote = "Absolute depth calibration off-center or cropped"
          continue
        }
        // Some editors bake a portrait rotation into both sets of pixels.
        // Transpose into the meter's landscape sensor coordinates. Composing
        // the inverse transpose with EXIF swaps 1…4 with 5…8 respectively.
        var aligned = tags
        let portrait = h > w
        if portrait {
          aligned[kCGImagePropertyOrientation as String] = orientation > 4 ? orientation - 4 : orientation + 4
        }
        let orientedMap = portrait ? map.applyingExifOrientation(.leftMirrored) : map
        guard let meter = PortionMeter.from(orientedMap)
        else {
          fallback.depthDiagnosticNote = "Absolute depth map could not be converted"
          continue
        }
        // JPEG depth has stronger compression artefacts than HEIC. On the
        // paired benchmark smoothing HEIC made no consistent improvement.
        let jpeg = CGImageSourceGetType(source) as String? == "public.jpeg"
        var sample = CameraSample(
          metadata: aligned,
          depth: jpeg ? meter.denoised() : meter,
          captureOrigin: .galleryAbsolute,
          depthDiagnosticNote: jpeg ? "Embedded calibrated depth (JPEG denoised)" : "Embedded calibrated depth (HEIC)",
          principalPointOffset: PortionMeter.principalOffset(from: orientedMap)
        )
        sample.hiResDepth = PortionMeter.highRes(from: orientedMap)
        // Require alignment and sufficient valid cells even for Fast, where
        // only the local mass estimate is used.
        if sample.alignedGrid(aspect: aspect) != nil { return sample }
        fallback.depthDiagnosticNote = "Embedded depth had fewer than 135/192 valid grid cells"
      } else if map.depthDataAccuracy == .relative,
                let exif = CGImagePropertyOrientation(rawValue: UInt32(orientation)) {
        if let rows = relativeLayers(map.applyingExifOrientation(exif)) {
          fallback.layers = rows
          fallback.captureOrigin = .galleryRelative
          fallback.depthDiagnosticNote = "Relative portrait disparity (4×4 depth layers only)"
        } else {
          fallback.depthDiagnosticNote = "Relative disparity too flat or sparse"
        }
      }
    }
    if !foundAux && fallback.depthDiagnosticNote == nil {
      fallback.depthDiagnosticNote = "No embedded depth data in photo"
    }
    return fallback
  }

  private static func bytesPerSample(_ format: UInt32) -> Int? {
    switch format {
    case kCVPixelFormatType_DepthFloat16, kCVPixelFormatType_DisparityFloat16: return 2
    case kCVPixelFormatType_DepthFloat32, kCVPixelFormatType_DisparityFloat32: return 4
    default: return nil
    }
  }

  static func relativeLayersFromLive(_ map: AVDepthData?, metadata: [String: Any]) -> [String]? {
    guard let map, map.depthDataAccuracy == .relative,
          let raw = (metadata[kCGImagePropertyOrientation as String] as? NSNumber)?.intValue,
          (1...8).contains(raw),
          let exif = CGImagePropertyOrientation(rawValue: UInt32(raw))
    else { return nil }
    return relativeLayers(map.applyingExifOrientation(exif))
  }

  // Relative disparity has no physical scale. Keep only robust near/middle/far
  // ordering in 16 upright regions. It never enters PortionMeter or measure_region.
  private static func relativeLayers(_ map: AVDepthData) -> [String]? {
    let format = kCVPixelFormatType_DisparityFloat32
    guard map.depthDataType == format || map.availableDepthDataTypes.contains(format) else { return nil }
    let buffer = map.converting(toDepthDataType: format).depthDataMap
    let w = CVPixelBufferGetWidth(buffer), h = CVPixelBufferGetHeight(buffer)
    guard CVPixelBufferGetPixelFormatType(buffer) == format,
          CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { return nil }
    defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
    guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
    let stride = CVPixelBufferGetBytesPerRow(buffer)
    var cells = [[Float]](repeating: [], count: 16)
    for y in 0..<64 {
      let row = base.advanced(by: ((2 * y + 1) * h / 128) * stride).assumingMemoryBound(to: Float.self)
      for x in 0..<64 {
        let z = row[(2 * x + 1) * w / 128]
        if z.isFinite && z > 0 { cells[y / 16 * 4 + x / 16].append(z) }
      }
    }
    let medians: [Float?] = cells.map { $0.count >= 180 ? $0.sorted()[$0.count / 2] : nil }
    let valid = medians.compactMap { $0 }.sorted()
    guard valid.count >= 12 else { return nil }
    let low = valid[1], high = valid[valid.count - 2]
    guard high > low * 1.12 else { return nil }
    let symbols = medians.map { value -> String in
      guard let value else { return "?" }
      let position = (value - low) / (high - low)
      return position < 0.33 ? "F" : position > 0.67 ? "N" : "M"
    }
    return (0..<4).map { symbols[($0 * 4)..<($0 * 4 + 4)].joined() }
  }
}

import Vision

/// Compact, sanitized summary of a recently scanned visually-matching meal from this session.
/// Sent only when Apple Vision FeaturePrint confirms a high-confidence multi-angle re-scan.
struct RecentScanContext: Codable, Equatable, Sendable {
  struct Ingredient: Codable, Equatable, Sendable {
    let name: String
    let grams: Double?
  }

  let status: String // "saved" or "undone"
  let similarity: Double
  let ageSeconds: Int
  let name: String
  let grams: Double
  let calories: Double
  let protein: Double
  let carbs: Double
  let fat: Double
  let ingredients: [Ingredient]
}

/// Ephemeral in-RAM Apple Vision FeaturePrint cache for multi-angle re-scan consistency.
/// Never persisted to disk and cleared on journal reset.
actor RecentScanCoherence {
  static let shared = RecentScanCoherence()

  enum Status: String, Sendable {
    case saved
    case undone
  }

  private struct Record {
    let id: String
    let vector: [Float]
    let timestamp: Date
    var status: Status
    var name: String
    var grams: Double
    var calories: Double
    var protein: Double
    var carbs: Double
    var fat: Double
    var ingredients: [RecentScanContext.Ingredient]
  }

  private var records: [Record] = []
  private let maxRecords = 12
  private let ttlSeconds: TimeInterval = 15 * 60

  /// Computes a normalized Apple Vision FeaturePrint vector (~12 ms on Neural Engine)
  /// and searches the recent in-RAM ring buffer for a multi-angle match of the same dish.
  func extractAndMatch(image: UIImage) -> (vector: [Float]?, match: RecentScanContext?) {
    let now = Date()
    prune(now: now)
    guard let vector = Self.featureVector(from: image) else { return (nil, nil) }

    var bestSaved: (record: Record, dist: Double)?
    var bestUndone: (record: Record, dist: Double)?

    for rec in records {
      guard rec.vector.count == vector.count else { continue }
      let age = now.timeIntervalSince(rec.timestamp)
      let threshold = age <= 90 ? 0.185 : 0.165
      let dist = Self.cosineDistance(vector, rec.vector)
      guard dist <= threshold else { continue }
      switch rec.status {
      case .saved:
        if bestSaved == nil || dist < bestSaved!.dist { bestSaved = (rec, dist) }
      case .undone:
        if bestUndone == nil || dist < bestUndone!.dist { bestUndone = (rec, dist) }
      }
    }

    // Prefer an active saved meal match; otherwise surface the undone match so the
    // server re-evaluates cleanly without copying a rejected estimate.
    let chosen = bestSaved ?? bestUndone
    guard let hit = chosen else { return (vector, nil) }
    let age = max(0, Int(now.timeIntervalSince(hit.record.timestamp).rounded()))
    let similarity = ((1.0 - hit.dist) * 1000).rounded() / 1000
    let context = RecentScanContext(
      status: hit.record.status.rawValue,
      similarity: min(1.0, max(0.0, similarity)),
      ageSeconds: age,
      name: hit.record.name,
      grams: hit.record.grams,
      calories: hit.record.calories,
      protein: hit.record.protein,
      carbs: hit.record.carbs,
      fat: hit.record.fat,
      ingredients: hit.record.ingredients
    )
    return (vector, context)
  }

  func recordScan(
    id: String,
    vector: [Float],
    status: Status,
    name: String,
    grams: Double,
    calories: Double,
    protein: Double,
    carbs: Double,
    fat: Double,
    ingredients: [RecentScanContext.Ingredient]
  ) {
    guard !vector.isEmpty, calories > 0 else { return }
    let now = Date()
    prune(now: now)
    records.removeAll { $0.id == id }
    let cleanName = Self.sanitizeCoherenceText(name, maxLength: 80)
    guard !cleanName.isEmpty, calories.isFinite, calories > 0, calories <= 10_000 else { return }
    let cleanIngredients: [RecentScanContext.Ingredient] = ingredients.prefix(8).compactMap { item in
      let n = Self.sanitizeCoherenceText(item.name, maxLength: 64)
      guard !n.isEmpty else { return nil }
      let g: Double? = item.grams.flatMap { val in
        guard val.isFinite else { return nil }
        let rounded = (val * 10).rounded() / 10
        return (rounded > 0 && rounded <= 10_000) ? rounded : nil
      }
      return RecentScanContext.Ingredient(name: n, grams: g)
    }
    func boundedMacro(_ v: Double, max: Double) -> Double {
      guard v.isFinite else { return 0 }
      return min(max, Swift.max(0, (v * 10).rounded() / 10))
    }
    records.append(Record(
      id: id,
      vector: vector,
      timestamp: now,
      status: status,
      name: cleanName,
      grams: boundedMacro(grams, max: 10_000),
      calories: boundedMacro(calories, max: 10_000),
      protein: boundedMacro(protein, max: 1_000),
      carbs: boundedMacro(carbs, max: 1_000),
      fat: boundedMacro(fat, max: 1_000),
      ingredients: cleanIngredients
    ))
    if records.count > maxRecords {
      records.removeFirst(records.count - maxRecords)
    }
  }

  func markSaved(id: String) {
    if let idx = records.firstIndex(where: { $0.id == id }) {
      records[idx].status = .saved
    }
  }

  func markUndone(id: String) {
    if let idx = records.firstIndex(where: { $0.id == id }) {
      records[idx].status = .undone
    }
  }

  func clear() {
    records.removeAll()
  }

  private func prune(now: Date) {
    records.removeAll { now.timeIntervalSince($0.timestamp) > ttlSeconds }
  }

  /// Strips characters rejected by `validRecentScan` on the Worker so a saved brand/label
  /// (e.g. containing `@` or control chars) can never cause a 400 `invalid_input` on re-scan.
  private static func sanitizeCoherenceText(_ raw: String, maxLength: Int) -> String {
    let stripped = raw
      .replacingOccurrences(of: #"(?i)https?:|www\."#, with: "", options: .regularExpression)
      .replacingOccurrences(of: #"[\u0000-\u001f\u007f<>@\u202a-\u202e]"#, with: " ", options: .regularExpression)
      .trimmingCharacters(in: .whitespacesAndNewlines)
    return String(stripped.prefix(maxLength)).trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private static func featureVector(from image: UIImage) -> [Float]? {
    guard let cg = image.cgImage else { return nil }
    let req = VNGenerateImageFeaturePrintRequest()
    let handler = VNImageRequestHandler(cgImage: cg, orientation: .up, options: [:])
    do {
      try handler.perform([req])
    } catch {
      return nil
    }
    guard let obs = req.results?.first as? VNFeaturePrintObservation,
          obs.elementType == .float,
          obs.elementCount > 0
    else { return nil }
    let count = obs.elementCount
    var vec = [Float](repeating: 0, count: count)
    let copied = obs.data.withUnsafeBytes { raw -> Bool in
      guard raw.count >= count * MemoryLayout<Float>.size else { return false }
      let src = raw.bindMemory(to: Float.self)
      for i in 0..<count { vec[i] = src[i] }
      return true
    }
    guard copied else { return nil }
    var normSq: Double = 0
    for v in vec { normSq += Double(v) * Double(v) }
    let norm = Float(sqrt(normSq))
    guard norm.isFinite, norm > 1e-6 else { return nil }
    for i in 0..<count { vec[i] /= norm }
    return vec
  }

  private static func cosineDistance(_ a: [Float], _ b: [Float]) -> Double {
    var dot: Double = 0
    for i in 0..<a.count { dot += Double(a[i]) * Double(b[i]) }
    return max(0.0, min(2.0, 1.0 - dot))
  }
}
#endif
