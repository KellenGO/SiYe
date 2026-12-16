// 四野 iOS 核心库 —— 请求签名。
//
// 原生签名能力：
// - B站：WBI（img_key + sub_key 走固定置换表 + MD5，匿名可签）；
// - 知乎：x-zse-96（md5(101_3_3.0 + 路径 + d_c0 + 固定串) 的查表混淆）；
// - 抖音：a_bogus（SM3 + RC4 + 自定义 Base64，与 `media_platform/douyin/abogus.py` 同源）。
// - 小红书：x-s / x-s-common 仍走官方网页内取数，移动端不重算。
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

// MARK: - Douyin a_bogus

/// 抖音 `a_bogus` 请求签名（纯 Swift 移植自 `media_platform/douyin/abogus.py` / `MyDouyin internal/sign/abogus.go`）。
public final class ABogusSigner: @unchecked Sendable {
    public static let salt = "dhzx"
    public static let payloadKey: [UInt8] = [0xD3]
    public static let pageID: UInt64 = 6241
    public static let aid: UInt64 = 6383
    public static let fortnightEpoch: Int64 = 1_721_836_800_000
    public static let alphabetS3: [Character] = Array("ckdp1h4ZKsUB80/Mfvw36XIgR25+WQAlEi7NLboqYTOPuzmFjJnryx9HVGDaStCe")
    public static let alphabetS4: [Character] = Array("Dkdpgh2ZmsQB80/MfvV36XI1R45-WUAlEixNLwoqYTOPuzKFjJnry79HbGcaStCe")
    public static let defaultBrowserInfo = "1920|947|1920|1032|1920|1032|1920|1080|Win32"

    private static let noiseMasks: [UInt8] = [0x91, 0x42, 0x2C]
    private static let dataMasks: [UInt8] = [0x6E, 0xBD, 0xD3]
    private static let fieldOrder: [Int] = [
        34, 44, 56, 61, 73, 29, 70, 45, 35, 49, 38, 66, 51, 68, 28, 48, 64, 47, 30, 71,
        26, 55, 31, 69, 59, 40, 62, 63, 27, 72, 41, 74, 57, 52, 42, 39, 33, 67, 53, 43,
        65, 46, 36, 24, 60, 32, 79, 80, 84, 85,
    ]

    public let userAgent: String
    public let browserInfo: String
    private let rngLock = Locked<(@Sendable (Int) -> Int)>( { upper in
        guard upper > 0 else { return 0 }
        return Int.random(in: 0..<upper)
    })

    public init(
        userAgent: String = BrowserIdentity.desktopChromeUserAgent,
        browserInfo: String = ABogusSigner.defaultBrowserInfo,
        nextRandom: (@Sendable (Int) -> Int)? = nil
    ) {
        let trimmed = userAgent.trimmingCharacters(in: .whitespacesAndNewlines)
        self.userAgent = trimmed.isEmpty ? BrowserIdentity.desktopChromeUserAgent : trimmed
        self.browserInfo = browserInfo
        if let nextRandom {
            self.rngLock.swap(nextRandom)
        }
    }

    public func sign(query: String, body: String = "", nowMillis: Int64? = nil) -> String {
        rngLock.update { rand in
            let ts = nowMillis ?? Int64(Date().timeIntervalSince1970 * 1000)
            let fields = Self.buildFields(
                query: query,
                body: body,
                nowMillis: ts,
                userAgent: userAgent,
                browserInfo: browserInfo
            )
            var version = Self.maskPair(1, 0, rand: rand)
            let probe = Self.probeNoise(rand: rand)
            let high = (rand(255) & 0x4D) | 0xB2
            version.append(contentsOf: Self.maskPair(1, 0, low: probe, high: high, rand: rand))

            var checksum: UInt8 = 0
            for byte in version {
                checksum ^= byte
            }

            var plain: [UInt8] = []
            plain.reserveCapacity(Self.fieldOrder.count + browserInfo.count + 8)
            for index in Self.fieldOrder {
                let value = fields[index] ?? 0
                checksum ^= value
                plain.append(value)
            }
            plain.append(contentsOf: Self.jsBytes(browserInfo))
            plain.append(contentsOf: Self.jsBytes("\((ts + 3) & 0xFF),"))
            plain.append(checksum)

            let header = Self.maskPair(3, 82, high: rand(40), rand: rand)
            let frame = Self.expandNoise(plain, rand: rand)
            var payload = version
            payload.append(contentsOf: frame)
            let sealed = Self.rc4(key: Self.payloadKey, data: payload)
            var combined = header
            combined.append(contentsOf: sealed)
            return Self.b64(combined, alphabet: Self.alphabetS4)
        }
    }

    static func jsBytes(_ text: String) -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(text.utf16.count)
        for unit in text.utf16 {
            let lo = UInt8(unit & 0xFF)
            let hi = UInt8((unit >> 8) & 0xFF)
            if hi != 0 { out.append(hi) }
            out.append(lo)
        }
        return out
    }

    static func digestTwice(_ text: String) -> [UInt8] {
        SM3.digest(SM3.digest(Array((text + salt).utf8)))
    }

    static func canaryOf(_ digest: [UInt8], sentinel: UInt8, offset: Int, fallback: UInt8) -> UInt8 {
        guard offset < digest.count else { return fallback }
        for byte in digest[offset...] where byte != sentinel {
            return byte
        }
        return fallback
    }

    static func rc4(key: [UInt8], data: [UInt8]) -> [UInt8] {
        var box = (0..<256).map { UInt8(255 - $0) }
        var j = 0
        let klen = key.count
        for i in 0..<256 {
            j = (j * Int(box[i]) + j + Int(key[i % klen])) % 256
            box.swapAt(i, j)
        }
        var out = [UInt8](repeating: 0, count: data.count)
        var i = 0
        j = 0
        for (n, ch) in data.enumerated() {
            i = (i + 1) % 256
            j = (j + Int(box[i])) % 256
            box.swapAt(i, j)
            out[n] = ch ^ box[(Int(box[i]) + Int(box[j])) % 256]
        }
        return out
    }

    static func b64(_ data: [UInt8], alphabet: [Character]) -> String {
        var out: [Character] = []
        out.reserveCapacity((data.count + 2) / 3 * 4)
        var offset = 0
        while offset < data.count {
            let end = min(offset + 3, data.count)
            let chunkLen = end - offset
            let b0 = UInt32(data[offset])
            let b1 = chunkLen > 1 ? UInt32(data[offset + 1]) : 0
            let b2 = chunkLen > 2 ? UInt32(data[offset + 2]) : 0
            let v = (b0 << 16) | (b1 << 8) | b2
            let shifts = [18, 12, 6, 0]
            for idx in 0..<4 where idx <= chunkLen {
                out.append(alphabet[Int((v >> shifts[idx]) & 0x3F)])
            }
            offset += 3
        }
        while out.count % 4 != 0 {
            out.append("=")
        }
        return String(out)
    }

    private static func probeNoise(rand: (Int) -> Int) -> Int {
        var v = rand(240)
        if v > 109 {
            v += (v % 2) + 1
        }
        return v & 0xFF
    }

    private static func maskPair(_ a: UInt8, _ b: UInt8, low: Int = -1, high: Int = -1, rand: (Int) -> Int) -> [UInt8] {
        let noise = rand(65535)
        let lVal = UInt8((low < 0 ? (noise & 0xFF) : low) & 0xFF)
        let hVal = UInt8((high < 0 ? ((noise >> 8) & 0xFF) : high) & 0xFF)
        return [
            (lVal & 0xAA) | (a & 0x55),
            (lVal & 0x55) | (a & 0xAA),
            (hVal & 0xAA) | (b & 0x55),
            (hVal & 0x55) | (b & 0xAA),
        ]
    }

    private static func expandNoise(_ body: [UInt8], rand: (Int) -> Int) -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity((body.count * 4) / 3 + 4)
        var offset = 0
        while offset < body.count {
            let end = min(offset + 3, body.count)
            let len = end - offset
            if len < 3 {
                out.append(body[offset])
                if len > 1 && body[offset + 1] != 0 {
                    out.append(body[offset + 1])
                }
                offset += 3
                continue
            }
            let noise = UInt8(rand(1000) & 0xFF)
            for i in 0..<3 {
                out.append((noise & noiseMasks[i]) | (body[offset + i] & dataMasks[i]))
            }
            out.append((body[offset] & noiseMasks[0]) | (body[offset + 1] & noiseMasks[1]) | (body[offset + 2] & noiseMasks[2]))
            offset += 3
        }
        return out
    }

    private static func buildFields(
        query: String,
        body: String,
        nowMillis: Int64,
        userAgent: String,
        browserInfo: String
    ) -> [Int: UInt8] {
        let qd = digestTwice(query)
        let bd = digestTwice(body)
        let udIn = Array(b64(rc4(key: [0, 1, 14], data: jsBytes(userAgent)), alphabet: alphabetS3).utf8)
        let ud = SM3.digest(udIn)

        let browserBytes = jsBytes(browserInfo)
        let tailBytes = jsBytes("\((nowMillis + 3) & 0xFF),")
        let fortnight = ((nowMillis - fortnightEpoch) / (1000 * 60 * 60 * 24 * 14)) & 0xFF

        var f: [Int: UInt8] = [
            24: 41,
            26: UInt8(fortnight),
            27: 6,
            28: 3,
            35: 1,
            36: 0,
            38: 0x21,
            39: 0,
            66: 3,
            79: UInt8(browserBytes.count & 0xFF),
            80: UInt8((browserBytes.count >> 8) & 0xFF),
            84: UInt8(tailBytes.count & 0xFF),
            85: UInt8((tailBytes.count >> 8) & 0xFF),
        ]

        func putLE(_ first: Int, _ val: UInt64, _ count: Int) {
            for i in 0..<count {
                f[first + i] = UInt8((val >> (8 * i)) & 0xFF)
            }
        }

        let ts = UInt64(bitPattern: nowMillis)
        putLE(29, ts, 6)
        putLE(44, 14, 4)
        putLE(40, 0, 4)
        putLE(60, ts &- 1, 6)
        putLE(67, pageID, 4)
        putLE(71, aid, 4)

        func chain(_ d: [UInt8], _ slots: (Int, Int, Int), _ i0: Int, _ i1: Int, _ canary: (Int, UInt8, UInt8)) {
            f[slots.0] = d[i0]
            f[slots.1] = d[i1]
            f[slots.2] = canaryOf(d, sentinel: canary.1, offset: canary.0, fallback: canary.2)
        }

        chain(qd, (48, 49, 51), 9, 18, (3, 11, 12))
        chain(bd, (52, 53, 55), 10, 19, (4, 8, 9))
        chain(ud, (56, 57, 59), 11, 21, (5, 12, 13))
        return f
    }
}
