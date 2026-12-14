// 四野 iOS 核心库 —— 请求签名。
//
// 四平台里只有 B站 WBI 与知乎 x-zse-96 能在设备端纯 Swift 重算：
// - B站：img_key + sub_key 走固定置换表 + MD5，公开协议，匿名可签。
// - 知乎：x-zse-96 是对 md5(101_3_3.0 + 路径 + d_c0 + 固定串) 的查表混淆，
//   需要登录 cookie 里的 d_c0，但算法是纯函数。
// - 小红书与抖音的搜索签名（x-s / x-s-common、a_bogus）与服务端脚本强绑定且
//   频繁改版，移动端**不重算**：改用官方网页内取数（WKWebView 里页面自己发请求），
//   与桌面端「复用官方页面响应」的取舍一致。
//
// 每个签名器都提供固定向量测试：签名错了平台只会回 403，不写死输入输出根本验不出来。

import Foundation

// MARK: - Bilibili WBI

/// B站 WBI 签名（`w_rid` + `wts`）。
///
/// 协议来源：`media_platform/bilibili/help.py`（桌面端与 OpenScope 均用此实现）。
public enum BilibiliWBI {
    /// 固定的 64 位置换表。不要「优化」它。
    static let mapTable: [Int] = [
        46, 47, 18, 2, 53, 8, 23, 32, 15, 50, 10, 31, 58, 3, 45, 35, 27, 43, 5, 49,
        33, 9, 42, 19, 29, 28, 14, 39, 12, 38, 41, 13, 37, 48, 7, 16, 24, 55, 40,
        61, 26, 17, 0, 1, 60, 51, 30, 4, 22, 25, 54, 21, 56, 59, 6, 63, 57, 62, 11,
        36, 20, 34, 44, 52,
    ]

    /// 由 img_key + sub_key 推出 32 位 mixin key。
    public static func mixinKey(imgKey: String, subKey: String) -> String {
        let combined = imgKey + subKey
        var salt = ""
        for index in mapTable where index < combined.count {
            salt.append(combined[combined.index(combined.startIndex, offsetBy: index)])
        }
        return String(salt.prefix(32))
    }

    /// 把 WBI 图片 URL 的末段文件名当作 key。
    /// 例如 `.../7cd084941338484aae1ad9425b84077c.png` → `7cd084941338484aae1ad9425b84077c`。
    public static func key(fromURL url: String) -> String {
        guard let last = url.split(separator: "/").last else { return "" }
        return String(last.split(separator: ".").first ?? "")
    }

    /// 对参数签名，返回含 `wts` 与 `w_rid` 的新参数表。
    ///
    /// 规则与桌面端一致：加 `wts` → 按 key 排序 → 过滤值里的 `!'()*` →
    /// form-urlencode → 拼 salt → MD5 得 `w_rid`。
    ///
    /// 注意返回的是**过滤之后**的参数表：`w_rid` 用过滤后的 query 计算，
    /// 如果返回未过滤的值，`queryString(signed)` 就会与签名不匹配，平台直接
    /// 判签名无效。
    public static func sign(
        _ parameters: [String: String],
        imgKey: String,
        subKey: String,
        timestamp: Int
    ) -> [String: String] {
        var filtered: [String: String] = [:]
        for (key, value) in parameters {
            filtered[key] = value.filter { !"!'()*".contains($0) }
        }
        filtered["wts"] = String(timestamp)
        let ordered = filtered.keys.sorted()
        let query = ordered.map { "\(formEncode($0))=\(formEncode(filtered[$0] ?? ""))" }.joined(separator: "&")
        let salt = mixinKey(imgKey: imgKey, subKey: subKey)
        filtered["w_rid"] = MD5.hexDigest(query + salt)
        return filtered
    }

    /// `application/x-www-form-urlencoded` 编码：空格为 `+`，其余非保留字符按 UTF-8 百分号编码。
    public static func formEncode(_ value: String) -> String {
        var out = ""
        out.reserveCapacity(value.utf8.count)
        for byte in value.utf8 {
            switch byte {
            case 0x30...0x39, 0x41...0x5A, 0x61...0x7A, 0x2D, 0x2E, 0x5F, 0x2A:
                out.append(Character(UnicodeScalar(byte)))
            case 0x20:
                out.append("+")
            default:
                out.append(String(format: "%%%02X", byte))
            }
        }
        return out
    }

    /// 把签好的参数表编成 query string（key 按字典序，与签名时一致）。
    public static func queryString(_ signed: [String: String]) -> String {
        signed.keys.sorted().map { "\(formEncode($0))=\(formEncode(signed[$0] ?? ""))" }.joined(separator: "&")
    }
}

// MARK: - Zhihu x-zse-96

/// 知乎 `x-zse-96` 请求签名。
///
/// 输入：请求路径（含 query，不含域名）、Cookie 里的 `d_c0`、可选的固定随机字节。
/// 输出：`x-zse-96` 与固定的 `x-zst-81`。
///
/// 移植自 `media_platform/zhihu/sign.py` 与 `libs/zhihu.js`。算法是纯函数，
/// 同一输入必须得到同一输出 —— 测试里用固定 `randByte` 验证。
public enum ZhihuSign {
    static let initStr: [Character] = Array("6fpLRqJO8M/c3jnYxFkUVC4ZIG12SiH=5v0mXDazWBTsuw7QetbKdoPyAl+hN9rgE")

    static let zk: [Int32] = [
        1170614578, 1024848638, 1413669199, -343334464, -766094290, -1373058082, -143119608, -297228157,
        1933479194, -971186181, -406453910, 460404854, -547427574, -1891326262, -1679095901, 2119585428,
        -2029270069, 2035090028, -1521520070, -5587175, -77751101, -2094365853, -1243052806, 1579901135,
        1321810770, 456816404, -1391643889, -229302305, 330002838, -788960546, 363569021, -1947871109,
    ]

    static let zb: [Int] = [
        20, 223, 245, 7, 248, 2, 194, 209, 87, 6, 227, 253, 240, 128, 222, 91,
        237, 9, 125, 157, 230, 93, 252, 205, 90, 79, 144, 199, 159, 197, 186, 167,
        39, 37, 156, 198, 38, 42, 43, 168, 217, 153, 15, 103, 80, 189, 71, 191,
        97, 84, 247, 95, 36, 69, 14, 35, 12, 171, 28, 114, 178, 148, 86, 182,
        32, 83, 158, 109, 22, 255, 94, 238, 151, 85, 77, 124, 254, 18, 4, 26,
        123, 176, 232, 193, 131, 172, 143, 142, 150, 30, 10, 146, 162, 62, 224, 218,
        196, 229, 1, 192, 213, 27, 110, 56, 231, 180, 138, 107, 242, 187, 54, 120,
        19, 44, 117, 228, 215, 203, 53, 239, 251, 127, 81, 11, 133, 96, 204, 132,
        41, 115, 73, 55, 249, 147, 102, 48, 122, 145, 106, 118, 74, 190, 29, 16,
        174, 5, 177, 129, 63, 113, 99, 31, 161, 76, 246, 34, 211, 13, 60, 68,
        207, 160, 65, 111, 82, 165, 67, 169, 225, 57, 112, 244, 155, 51, 236, 200,
        233, 58, 61, 47, 100, 137, 185, 64, 17, 70, 234, 163, 219, 108, 170, 166,
        59, 149, 52, 105, 24, 212, 78, 173, 45, 0, 116, 226, 119, 136, 206, 135,
        175, 195, 25, 92, 121, 208, 126, 139, 3, 75, 141, 21, 130, 98, 241, 40,
        154, 66, 184, 49, 181, 46, 243, 88, 101, 183, 8, 23, 72, 188, 104, 179,
        210, 134, 250, 201, 164, 89, 216, 202, 220, 50, 221, 152, 140, 33, 235, 214,
    ]

    static let arrayOffset: [Int] = [48, 53, 57, 48, 53, 51, 102, 55, 100, 49, 53, 101, 48, 49, 100, 55]

    /// 固定的 `x-zst-81` 值。与桌面端一致，不随请求变化。
    static let tc =
        "3_2.0aR_sn77yn6O92wOB8hPZnQr0EMYxc4f18wNBUgpTQ6nxERFZfTY0-4Lm-h3_tufIwJS8gcxTgJS_"
        + "AuPZNcXCTwxI78YxEM20s4PGDwN8gGcYAupMWufIoLVqr4gxrRPOI0cY7HL8qun9g93mFukyigcmebS_"
        + "FwOYPRP0E4rZUrN9DDom3hnynAUMnAVPF_PhaueTFH9fQL39OCCqYTxfb0rfi9wfPhSM6vxGDJo_rBHpQ"
        + "GNmBBLqPJHK2_w8C9eTVMO9Z9NOrMtfhGH_DgpM-BNM1DOxScLG3gg1Hre1FCXKQcXKkrSL1r9GWDXMk8"
        + "wqBLNmbRH96BtOFqVZ7UYG3gC8D9cMS7Y9UrHLVCLZPJO8_CL_6GNCOg_zhJS8PbXmGTcBpgxfkieOPh"
        + "Nfthtf2gC_qD3YOce8nCwG2uwBOqeMoML9NBC1xb9yk6SuJhHLK7SM6LVfCve_3vLKlqcL6TxL_UosDv"
        + "HLxrHmWgxBQ8Xs"

    static let dc0Pattern = try! NSRegularExpression(pattern: "d_c0=([^;]+)", options: [])

    @inline(__always)
    private static func u32(_ value: Int32) -> UInt32 { UInt32(bitPattern: value) }

    @inline(__always)
    private static func rotl32(_ value: Int32, _ shift: Int) -> Int32 {
        let u = u32(value)
        let rotated = (u << UInt32(shift)) | (u >> UInt32(32 - shift))
        return Int32(bitPattern: rotated)
    }

    private static func putU32(_ value: Int32, into out: inout [Int], at index: Int) {
        let u = u32(value)
        out[index] = Int((u >> 24) & 0xFF)
        out[index + 1] = Int((u >> 16) & 0xFF)
        out[index + 2] = Int((u >> 8) & 0xFF)
        out[index + 3] = Int(u & 0xFF)
    }

    private static func getU32(_ buffer: [Int], _ index: Int) -> Int32 {
        let value =
            (UInt32(buffer[index] & 0xFF) << 24)
            | (UInt32(buffer[index + 1] & 0xFF) << 16)
            | (UInt32(buffer[index + 2] & 0xFF) << 8)
            | UInt32(buffer[index + 3] & 0xFF)
        return Int32(bitPattern: value)
    }

    private static func roundG(_ value: Int32) -> Int32 {
        let u = u32(value)
        let n0 = Int32(zb[Int((u >> 24) & 0xFF)])
        let n1 = Int32(zb[Int((u >> 16) & 0xFF)])
        let n2 = Int32(zb[Int((u >> 8) & 0xFF)])
        let n3 = Int32(zb[Int(u & 0xFF)])
        let r = (n0 << 24) | (n1 << 16) | (n2 << 8) | n3
        return r ^ rotl32(r, 2) ^ rotl32(r, 10) ^ rotl32(r, 18) ^ rotl32(r, 24)
    }

    private static func blockRound(_ input: [Int]) -> [Int] {
        var n = [Int32](repeating: 0, count: 36)
        n[0] = getU32(input, 0)
        n[1] = getU32(input, 4)
        n[2] = getU32(input, 8)
        n[3] = getU32(input, 12)
        for round in 0..<32 {
            let mixed = n[round + 1] ^ n[round + 2] ^ n[round + 3] ^ zk[round]
            n[round + 4] = n[round] ^ roundG(mixed)
        }
        var out = [Int](repeating: 0, count: 16)
        putU32(n[35], into: &out, at: 0)
        putU32(n[34], into: &out, at: 4)
        putU32(n[33], into: &out, at: 8)
        putU32(n[32], into: &out, at: 12)
        return out
    }

    private static func chainBlocks(_ input: [Int], _ initial: [Int]) -> [Int] {
        var out: [Int] = []
        var t = initial
        var index = 0
        while index < input.count {
            var mixed = [Int](repeating: 0, count: 16)
            for slot in 0..<16 {
                let source = index + slot < input.count ? input[index + slot] : 14
                mixed[slot] = source ^ t[slot]
            }
            t = blockRound(mixed)
            out.append(contentsOf: t)
            index += 16
        }
        return out
    }

    private static func encodeHead(_ head: [Int]) -> [Int] {
        var mixed = [Int](repeating: 0, count: 16)
        for index in 0..<16 {
            mixed[index] = (head[index] ^ arrayOffset[index]) ^ 42
        }
        return blockRound(mixed)
    }

    private static func encodeTriplet(_ ar: ArraySlice<Int>) -> [Int] {
        let a = ar[ar.startIndex]
        let b = ar[ar.startIndex + 1]
        let c = ar[ar.startIndex + 2]
        let e = (a & 0xFF) | ((b & 0xFF) << 8) | ((c & 0xFF) << 16)
        return [e & 63, (e >> 6) & 63, (e >> 12) & 63, (e >> 18) & 63]
    }

    /// 由 MD5 十六进制串生成 `x-zse-96`。
    ///
    /// `randByte` 缺省时随机取 0..126；测试注入固定值。
    public static func zse96(md5Hex: String, randByte: Int? = nil) -> String {
        let prefix = (randByte ?? Int.random(in: 0..<127)) & 0x7F
        var initArray: [Int] = [prefix, 0] + md5Hex.map { Int($0.asciiValue ?? 0) }
        while initArray.count < 48 {
            initArray.append(14)
        }
        let head = encodeHead(Array(initArray[0..<16]))
        let tail = chainBlocks(Array(initArray[16..<48]), head)
        var buffer = head + tail
        for index in stride(from: 47, through: 0, by: -4) {
            buffer[index] ^= 58
        }
        buffer.reverse()
        var encoded: [Int] = []
        var cursor = 0
        while cursor + 3 <= buffer.count {
            encoded.append(contentsOf: encodeTriplet(buffer[cursor..<(cursor + 3)]))
            cursor += 3
        }
        let body = String(encoded.map { initStr[$0] })
        return "2.0_" + body
    }

    /// 从 Cookie 字符串里取 `d_c0`。
    public static func dc0(fromCookie cookie: String) -> String {
        let ns = cookie as NSString
        guard let match = dc0Pattern.firstMatch(in: cookie, options: [], range: NSRange(location: 0, length: ns.length)) else {
            return ""
        }
        return ns.substring(with: match.range(at: 1))
    }

    /// 完整签名：返回 `x-zse-96` 与 `x-zst-81` 两个头。
    public static func headers(path: String, cookie: String, randByte: Int? = nil) -> [String: String] {
        let joined = "101_3_3.0+\(path)+\(dc0(fromCookie: cookie))+\(tc)"
        let md5Hex = MD5.hexDigest(joined)
        return [
            "x-zst-81": tc,
            "x-zse-96": zse96(md5Hex: md5Hex, randByte: randByte),
        ]
    }
}
