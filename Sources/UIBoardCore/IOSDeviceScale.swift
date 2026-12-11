import CoreGraphics

/// Screenshot pixel size → effective scale (pixels per point), keyed by [short edge, long edge] so landscape
/// shots match too. Sizes from the Simulator device profiles and Apple's specs.
/// mini and Plus phones are listed twice: the physical panel (2.88 / 2.61) and the 3x render buffer, which give
/// the same points. Ceiling: an unknown size has no scale, so its review has no `scale` / `pt` lines; add a row
/// when Apple ships a new screen.
enum IOSDeviceScale {
    static let table: [[Int]: Double] = [
        [640, 1136]: 2,      // iPhone SE (1st)
        [750, 1334]: 2,      // iPhone 6s/7/8, SE (2nd/3rd)
        [828, 1792]: 2,      // iPhone XR, 11
        [1080, 1920]: 2.61,  // iPhone 6s/7/8 Plus, physical panel (414×736 pt)
        [1080, 2340]: 2.88,  // iPhone 12/13 mini, physical panel (375×812 pt)
        [1125, 2436]: 3,     // iPhone X, XS, 11 Pro (and the mini render buffer)
        [1170, 2532]: 3,     // iPhone 12/13/14, 12/13 Pro, 16e
        [1179, 2556]: 3,     // iPhone 14 Pro, 15, 15 Pro, 16
        [1206, 2622]: 3,     // iPhone 16 Pro, 17, 17 Pro
        [1242, 2208]: 3,     // iPhone 6s/7/8 Plus, render buffer
        [1242, 2688]: 3,     // iPhone XS Max, 11 Pro Max
        [1260, 2736]: 3,     // iPhone Air
        [1284, 2778]: 3,     // iPhone 12/13 Pro Max, 14 Plus
        [1290, 2796]: 3,     // iPhone 14 Pro Max, 15 Plus/Pro Max, 16 Plus
        [1320, 2868]: 3,     // iPhone 16 Pro Max, 17 Pro Max
        [1488, 2266]: 2,     // iPad mini (6th / A17 Pro)
        [1536, 2048]: 2,     // iPad (5th/6th), Air 2, mini 4/5, Pro 9.7"
        [1620, 2160]: 2,     // iPad (7th–9th)
        [1640, 2360]: 2,     // iPad (10th / A16), Air (4th/5th, 11" M2/M3)
        [1668, 2224]: 2,     // iPad Air (3rd), Pro 10.5"
        [1668, 2388]: 2,     // iPad Pro 11" (1st–4th)
        [1668, 2420]: 2,     // iPad Pro 11" (M4)
        [2048, 2732]: 2,     // iPad Pro 12.9" (1st–6th), Air 13" (M2/M3)
        [2064, 2752]: 2,     // iPad Pro 13" (M4)
    ]

    static func scale(for size: CGSize) -> Double? {
        let width = Int(size.width.rounded()), height = Int(size.height.rounded())
        return table[[min(width, height), max(width, height)]]
    }
}
