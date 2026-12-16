// 签名与摘要算法测试。
//
// 这些算法的错误方式很隐蔽：签名错了平台只回 403，看起来像被风控；
// 摘要错了 wbi 的 w_rid 就永远是错的。所以全部用桌面端参考实现
// （Python）生成的固定向量做硬断言，而不是自己跟自己比。

import XCTest
@testable import SiYeCore

final class SignerTests: XCTestCase {
    private func vectors() throws -> [String: Any] {
        try Fixtures.json("signing_vectors.json")
    }

    // MARK: MD5

    func testMD5Vectors() throws {
        let rows = try XCTUnwrap(vectors()["md5"] as? [[String]])
        for row in rows {
            XCTAssertEqual(MD5.hexDigest(row[0]), row[1], "md5(\(row[0]))")
        }
    }

    // MARK: SM3

    func testSM3Vectors() throws {
        let rows = try XCTUnwrap(vectors()["sm3"] as? [[String]])
        for row in rows {
            let digest = SM3.digest(Array(row[0].utf8))
            let hex = digest.map { String(format: "%02x", $0) }.joined()
            XCTAssertEqual(hex, row[1], "sm3(\(row[0]))")
        }
    }

    // MARK: B站 WBI

    func testWBIMixinKeyAndSignature() throws {
        let wbi = try XCTUnwrap(vectors()["wbi"] as? [String: Any])
        let imgKey = try XCTUnwrap(wbi["imgKey"] as? String)
        let subKey = try XCTUnwrap(wbi["subKey"] as? String)
        let params = try XCTUnwrap(wbi["params"] as? [String: String])
        let timestamp = try XCTUnwrap(wbi["timestamp"] as? Int)
        let mixinKey = try XCTUnwrap(wbi["mixinKey"] as? String)
        let query = try XCTUnwrap(wbi["query"] as? String)
        let wRid = try XCTUnwrap(wbi["wRid"] as? String)

        XCTAssertEqual(BilibiliWBI.mixinKey(imgKey: imgKey, subKey: subKey), mixinKey)

        let signed = BilibiliWBI.sign(params, imgKey: imgKey, subKey: subKey, timestamp: timestamp)
        XCTAssertEqual(signed["w_rid"], wRid)
        XCTAssertEqual(signed["wts"], String(timestamp))
        // 签名用的 query（排序、编码、过滤后）必须与参考实现逐字节一致。
        var withoutRid = signed
        withoutRid.removeValue(forKey: "w_rid")
        XCTAssertEqual(BilibiliWBI.queryString(withoutRid), query)
    }

    func testWBIKeyFromURL() {
        XCTAssertEqual(
            BilibiliWBI.key(fromURL: "https://i0.hdslb.com/bfs/wbi/7cd084941338484aae1ad9425b84077c.png"),
            "7cd084941338484aae1ad9425b84077c"
        )
        XCTAssertEqual(BilibiliWBI.key(fromURL: "https://x/y.png"), "y")
        XCTAssertEqual(BilibiliWBI.key(fromURL: ""), "")
    }

    func testWBIStripsExclamationCharacters() {
        let signed = BilibiliWBI.sign(
            ["keyword": "a!b'c(d)e*f", "page": "1"],
            imgKey: String(repeating: "a", count: 32),
            subKey: String(repeating: "b", count: 32),
            timestamp: 1
        )
        // 去掉 `!'()*` 之后只剩字母。
        XCTAssertEqual(signed["keyword"], "abcdef")
        // w_rid 必须是 32 位十六进制。
        XCTAssertEqual(signed["w_rid"]?.count, 32)
    }

    func testWBIAppendsSignatureToQuery() {
        let signed = BilibiliWBI.sign(["a": "1", "b": "2"], imgKey: "k", subKey: "s", timestamp: 99)
        let query = BilibiliWBI.queryString(signed)
        XCTAssertTrue(query.hasPrefix("a=1&b=2&w_rid="), "query should be sorted with w_rid after b: \(query)")
        XCTAssertTrue(query.hasSuffix("&wts=99"), "wts must be included: \(query)")
    }

    // MARK: 知乎 x-zse-96

    func testZhihuSignatureVectors() throws {
        let rows = try XCTUnwrap(vectors()["zhihu"] as? [[String: Any]])
        for row in rows {
            let path = try XCTUnwrap(row["path"] as? String)
            let cookie = try XCTUnwrap(row["cookie"] as? String)
            let randByte = try XCTUnwrap(row["randByte"] as? Int)
            let expected = try XCTUnwrap(row["xZse96"] as? String)
            let md5Hex = try XCTUnwrap(row["md5Hex"] as? String)

            XCTAssertEqual(ZhihuSign.dc0(fromCookie: cookie), "\"development-fixture\"")
            XCTAssertEqual(ZhihuSign.zse96(md5Hex: md5Hex, randByte: randByte), expected, "zse96 for \(path)")
            let headers = ZhihuSign.headers(path: path, cookie: cookie, randByte: randByte)
            XCTAssertEqual(headers["x-zse-96"], expected)
            XCTAssertEqual(headers["x-zst-81"], row["xZst81"] as? String)
        }
    }

    func testZhihuDC0Extraction() {
        XCTAssertEqual(ZhihuSign.dc0(fromCookie: "a=1; d_c0=abc123; z_c0=zzz"), "abc123")
        XCTAssertEqual(ZhihuSign.dc0(fromCookie: "d_c0=\"quoted\"; other=1"), "\"quoted\"")
        XCTAssertEqual(ZhihuSign.dc0(fromCookie: "nothing=here"), "")
    }

    func testZhihuSignatureDependsOnPathAndCookie() {
        let a = ZhihuSign.headers(path: "/api/v4/me", cookie: "d_c0=aaa", randByte: 1)
        let b = ZhihuSign.headers(path: "/api/v4/me", cookie: "d_c0=bbb", randByte: 1)
        let c = ZhihuSign.headers(path: "/api/v4/search_v3", cookie: "d_c0=aaa", randByte: 1)
        XCTAssertNotEqual(a["x-zse-96"], b["x-zse-96"])
        XCTAssertNotEqual(a["x-zse-96"], c["x-zse-96"])
        XCTAssertEqual(a["x-zst-81"], b["x-zst-81"])
    }

    // MARK: 知乎知识：x-zst-81 固定值

    func testZhihuZst81MatchesReferencePrefix() throws {
        let rows = try XCTUnwrap(vectors()["zhihu"] as? [[String: Any]])
        let expected = try XCTUnwrap(rows.first?["xZst81"] as? String)
        let headers = ZhihuSign.headers(path: "/api/v4/me", cookie: "d_c0=x", randByte: 1)
        XCTAssertEqual(headers["x-zst-81"], expected)
    }

    // MARK: SHA-256

    func testSHA256Vectors() throws {
        let rows = try XCTUnwrap(vectors()["sha256"] as? [[String]])
        for row in rows {
            XCTAssertEqual(SHA256.hexDigest(row[0]), row[1], "sha256(\(row[0]))")
        }
    }

    // MARK: 抖音 a_bogus

    func testABogusMatchesPythonReferenceVectors() throws {
        let rows = try XCTUnwrap(vectors()["abogusFixedRng"] as? [[String: Any]])
        for row in rows {
            let query = try XCTUnwrap(row["query"] as? String)
            let body = try XCTUnwrap(row["body"] as? String)
            let userAgent = try XCTUnwrap(row["userAgent"] as? String)
            let nowMillis = try XCTUnwrap((row["nowMillis"] as? NSNumber)?.int64Value)
            let expected = try XCTUnwrap(row["aBogus"] as? String)

            let rngState = Locked<Int64>(123_456_789)
            let signer = ABogusSigner(userAgent: userAgent) { stop in
                rngState.update { state in
                    state = (1_103_515_245 * state + 12_345) & 0x7FFF_FFFF
                    return Int(state % Int64(stop))
                }
            }
            let signed = signer.sign(query: query, body: body, nowMillis: nowMillis)
            XCTAssertEqual(signed, expected, "a_bogus mismatch for \(query)")
        }
    }
}
