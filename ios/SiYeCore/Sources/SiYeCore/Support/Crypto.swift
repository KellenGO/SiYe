// 四野 iOS 核心库 —— 摘要算法。
//
// 只实现签名真正需要的三种：MD5（B站 wbi、知乎 x-zse-96 的输入）、SHA-1
// （签名无关，但平台用得上时不必再引依赖，暂不实现）、SM3（抖音 a_bogus）。
// 自己实现而不是依赖 CryptoKit，是为了让同一份代码在 Windows 上可测：
// CryptoKit 在非 Apple 平台不存在，而签名一旦出错只表现为「平台 HTTP 403」，
// 排查成本极高。

import Foundation

/// MD5（RFC 1321）。用于 B站 wbi 的 `w_rid` 与知乎签名的输入摘要。
///
/// 只做协议用途，不做安全存储 —— 需要抗碰撞时不要用这个类型。
public enum MD5 {
    private static let s: [UInt32] = [
        7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22, 7, 12, 17, 22,
        5, 9, 14, 20, 5, 9, 14, 20, 5, 9, 14, 20, 5, 9, 14, 20,
        4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23, 4, 11, 16, 23,
        6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21, 6, 10, 15, 21,
    ]

    private static let k: [UInt32] = (0..<64).map { i in
        let value = abs(sin(Double(i + 1)) * 4294967296.0)
        return UInt32(truncatingIfNeeded: Int64(value))
    }

    /// 原始 16 字节摘要。
    public static func digest(_ data: [UInt8]) -> [UInt8] {
        var message = data
        let bitLength = UInt64(data.count) &* 8
        message.append(0x80)
        while message.count % 64 != 56 {
            message.append(0)
        }
        for shift in stride(from: 0, through: 56, by: 8) {
            message.append(UInt8(truncatingIfNeeded: bitLength >> UInt64(shift)))
        }

        var a0: UInt32 = 0x6745_2301
        var b0: UInt32 = 0xefcd_ab89
        var c0: UInt32 = 0x98ba_dcfe
        var d0: UInt32 = 0x1032_5476

        var chunk = [UInt32](repeating: 0, count: 16)
        var offset = 0
        while offset < message.count {
            for index in 0..<16 {
                let base = offset + index * 4
                chunk[index] =
                    UInt32(message[base])
                    | (UInt32(message[base + 1]) << 8)
                    | (UInt32(message[base + 2]) << 16)
                    | (UInt32(message[base + 3]) << 24)
            }

            var a = a0
            var b = b0
            var c = c0
            var d = d0
            for i in 0..<64 {
                var f: UInt32
                var g: Int
                switch i {
                case 0..<16:
                    f = (b & c) | (~b & d)
                    g = i
                case 16..<32:
                    f = (d & b) | (~d & c)
                    g = (5 * i + 1) % 16
                case 32..<48:
                    f = b ^ c ^ d
                    g = (3 * i + 5) % 16
                default:
                    f = c ^ (b | ~d)
                    g = (7 * i) % 16
                }
                f = f &+ a &+ k[i] &+ chunk[g]
                a = d
                d = c
                c = b
                let rotated = (f << s[i]) | (f >> (32 - s[i]))
                b = b &+ rotated
            }

            a0 = a0 &+ a
            b0 = b0 &+ b
            c0 = c0 &+ c
            d0 = d0 &+ d
            offset += 64
        }

        var out = [UInt8]()
        out.reserveCapacity(16)
        for word in [a0, b0, c0, d0] {
            out.append(UInt8(truncatingIfNeeded: word))
            out.append(UInt8(truncatingIfNeeded: word >> 8))
            out.append(UInt8(truncatingIfNeeded: word >> 16))
            out.append(UInt8(truncatingIfNeeded: word >> 24))
        }
        return out
    }

    /// UTF-8 文本的十六进制摘要（小写）。
    public static func hexDigest(_ text: String) -> String {
        hexDigest(Array(text.utf8))
    }

    public static func hexDigest(_ data: [UInt8]) -> String {
        let digits: [Character] = Array("0123456789abcdef")
        var out = String()
        out.reserveCapacity(data.count * 2)
        for byte in digest(data) {
            out.append(digits[Int(byte >> 4)])
            out.append(digits[Int(byte & 0x0f)])
        }
        return out
    }
}

/// SM3（GB/T 32905-2016）。抖音 `a_bogus` 用它做两次摘要。
public enum SM3 {
    private static let iv: [UInt32] = [
        0x7380_166F, 0x4914_B2B9, 0x1724_42D7, 0xDA8A_0600,
        0xA96F_30BC, 0x1631_38AA, 0xE38D_EE4D, 0xB0FB_0E4E,
    ]

    @inline(__always)
    private static func rotl(_ value: UInt32, _ count: UInt32) -> UInt32 {
        let shift = count & 31
        if shift == 0 { return value }
        return (value << shift) | (value >> (32 - shift))
    }

    private static func p0(_ x: UInt32) -> UInt32 { x ^ rotl(x, 9) ^ rotl(x, 17) }
    private static func p1(_ x: UInt32) -> UInt32 { x ^ rotl(x, 15) ^ rotl(x, 23) }

    /// 32 字节摘要。
    public static func digest(_ data: [UInt8]) -> [UInt8] {
        var message = data
        let bitLength = UInt64(data.count) &* 8
        message.append(0x80)
        while message.count % 64 != 56 {
            message.append(0)
        }
        for shift in stride(from: 56, through: 0, by: -8) {
            message.append(UInt8(truncatingIfNeeded: bitLength >> UInt64(shift)))
        }

        var state = iv
        var w = [UInt32](repeating: 0, count: 68)
        var offset = 0
        while offset < message.count {
            for index in 0..<16 {
                let base = offset + index * 4
                w[index] =
                    (UInt32(message[base]) << 24)
                    | (UInt32(message[base + 1]) << 16)
                    | (UInt32(message[base + 2]) << 8)
                    | UInt32(message[base + 3])
            }
            for j in 16..<68 {
                let x = w[j - 16] ^ w[j - 9] ^ rotl(w[j - 3], 15)
                w[j] = p1(x) ^ rotl(w[j - 13], 7) ^ w[j - 6]
            }

            var a = state[0], b = state[1], c = state[2], d = state[3]
            var e = state[4], f = state[5], g = state[6], h = state[7]
            for j in 0..<64 {
                let t: UInt32 = j < 16 ? 0x79CC_4519 : 0x7A87_9D8A
                let ff: UInt32 = j < 16 ? (a ^ b ^ c) : ((a & b) | (a & c) | (b & c))
                let gg: UInt32 = j < 16 ? (e ^ f ^ g) : ((e & f) | (~e & g))
                let a12 = rotl(a, 12)
                let ss1 = rotl((a12 &+ e &+ rotl(t, UInt32(j))) & 0xFFFF_FFFF, 7)
                let ss2 = ss1 ^ a12
                let tt1 = (ff &+ d &+ ss2 &+ (w[j] ^ w[j + 4])) & 0xFFFF_FFFF
                let tt2 = (gg &+ h &+ ss1 &+ w[j]) & 0xFFFF_FFFF
                d = c
                c = rotl(b, 9)
                b = a
                a = tt1
                h = g
                g = rotl(f, 19)
                f = e
                e = tt2 ^ rotl(tt2, 9) ^ rotl(tt2, 17)
            }

            state[0] ^= a
            state[1] ^= b
            state[2] ^= c
            state[3] ^= d
            state[4] ^= e
            state[5] ^= f
            state[6] ^= g
            state[7] ^= h
            offset += 64
        }

        var out = [UInt8]()
        out.reserveCapacity(32)
        for word in state {
            out.append(UInt8(truncatingIfNeeded: word >> 24))
            out.append(UInt8(truncatingIfNeeded: word >> 16))
            out.append(UInt8(truncatingIfNeeded: word >> 8))
            out.append(UInt8(truncatingIfNeeded: word))
        }
        return out
    }
}
