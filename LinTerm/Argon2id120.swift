import Foundation

/// Argon2id (RFC 9106, version 0x13, p=1) 纯 Swift 实现，
/// 供梦盒迁移备份导入候选 KDF 使用。CryptoKit 无 Argon2。
enum Argon2id120 {
    // MARK: Blake2b
    private static let iv: [UInt64] = [
        0x6a09e667f3bcc908, 0xbb67ae8584caa73b,
        0x3c6ef372fe94f82b, 0xa54ff53a5f1d36f1,
        0x510e527fade682d1, 0x9b05688c2b3e6c1f,
        0x1f83d9abfb41bd6b, 0x5be0cd19137e2179,
    ]
    private static let sigma: [[Int]] = [
        [0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15],
        [14,10,4,8,9,15,13,6,1,12,0,2,11,7,5,3],
        [11,8,12,0,5,2,15,13,10,14,3,6,7,1,9,4],
        [7,9,3,1,13,12,11,14,2,6,5,10,4,0,15,8],
        [9,0,5,7,2,4,6,10,1,11,12,3,8,15,13,14],
        [2,12,6,10,0,11,8,3,4,13,7,5,15,14,1,9],
        [12,5,1,15,14,13,4,10,0,7,6,3,9,2,8,11],
        [13,11,7,14,12,1,3,9,5,0,15,4,8,6,2,10],
        [6,15,14,9,11,3,0,8,12,2,13,7,1,4,10,5],
        [10,2,8,4,7,6,1,5,15,11,9,14,3,12,13,0],
        [0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15],
        [14,10,4,8,9,15,13,6,1,12,0,2,11,7,5,3],
    ]
    private static func rotr(_ x: UInt64, _ n: Int) -> UInt64 {
        (x >> n) | (x << (64 - n))
    }
    static func blake2b(_ data: Data, outLen: Int) -> Data {
        var h = iv
        h[0] ^= 0x0101_0000 ^ UInt64(outLen)
        var offset = 0
        var counter: UInt64 = 0
        let bytes = [UInt8](data)
        func compress(_ block: [UInt8], _ last: Bool) {
            var m = [UInt64](repeating: 0, count: 16)
            for i in 0..<16 {
                var w: UInt64 = 0
                for j in 0..<8 {
                    w |= UInt64(block[i * 8 + j]) << (8 * j)
                }
                m[i] = w
            }
            var v = h + iv
            v[12] ^= counter
            if last { v[14] = ~v[14] }
            func g(_ a: Int, _ b: Int, _ c: Int, _ d: Int,
                   _ x: UInt64, _ y: UInt64) {
                v[a] = v[a] &+ v[b] &+ x
                v[d] = rotr(v[d] ^ v[a], 32)
                v[c] = v[c] &+ v[d]
                v[b] = rotr(v[b] ^ v[c], 24)
                v[a] = v[a] &+ v[b] &+ y
                v[d] = rotr(v[d] ^ v[a], 16)
                v[c] = v[c] &+ v[d]
                v[b] = rotr(v[b] ^ v[c], 63)
            }
            for round in 0..<12 {
                let s = sigma[round]
                g(0,4,8,12, m[s[0]], m[s[1]])
                g(1,5,9,13, m[s[2]], m[s[3]])
                g(2,6,10,14, m[s[4]], m[s[5]])
                g(3,7,11,15, m[s[6]], m[s[7]])
                g(0,5,10,15, m[s[8]], m[s[9]])
                g(1,6,11,12, m[s[10]], m[s[11]])
                g(2,7,8,13, m[s[12]], m[s[13]])
                g(3,4,9,14, m[s[14]], m[s[15]])
            }
            for i in 0..<8 { h[i] ^= v[i] ^ v[i + 8] }
        }
        while bytes.count - offset > 128 {
            counter &+= 128
            compress(Array(bytes[offset..<(offset + 128)]), false)
            offset += 128
        }
        var lastBlock = [UInt8](repeating: 0, count: 128)
        let remaining = bytes.count - offset
        for i in 0..<remaining { lastBlock[i] = bytes[offset + i] }
        counter &+= UInt64(remaining)
        compress(lastBlock, true)
        var out = Data()
        for w in h {
            for j in 0..<8 { out.append(UInt8((w >> (8 * j)) & 0xff)) }
        }
        return Data(out.prefix(outLen))
    }
    /// H' variable-length hash (RFC 9106 §3.2.1)
    private static func hPrime(_ data: Data, outLen: Int) -> Data {
        var le = Data()
        var v = UInt32(outLen)
        for _ in 0..<4 { le.append(UInt8(v & 0xff)); v >>= 8 }
        if outLen <= 64 {
            return blake2b(le + data, outLen: outLen)
        }
        var out = Data()
        var cur = blake2b(le + data, outLen: 64)
        out.append(cur.prefix(32))
        var remaining = outLen - 32
        while remaining > 64 {
            cur = blake2b(cur, outLen: 64)
            out.append(cur.prefix(32))
            remaining -= 32
        }
        out.append(blake2b(cur, outLen: remaining))
        return out
    }

    // MARK: Argon2 compression
    private typealias Block = [UInt64] // 128 words
    private static func fBlaMka(_ x: UInt64, _ y: UInt64) -> UInt64 {
        x &+ y &+ 2 &* (x & 0xffff_ffff) &* (y & 0xffff_ffff)
    }
    private static func gBla(_ v: inout Block, _ a: Int, _ b: Int,
                             _ c: Int, _ d: Int) {
        v[a] = fBlaMka(v[a], v[b]); v[d] = rotr(v[d] ^ v[a], 32)
        v[c] = fBlaMka(v[c], v[d]); v[b] = rotr(v[b] ^ v[c], 24)
        v[a] = fBlaMka(v[a], v[b]); v[d] = rotr(v[d] ^ v[a], 16)
        v[c] = fBlaMka(v[c], v[d]); v[b] = rotr(v[b] ^ v[c], 63)
    }
    private static func roundP(_ v: inout Block, _ idx: [Int]) {
        gBla(&v, idx[0], idx[4], idx[8], idx[12])
        gBla(&v, idx[1], idx[5], idx[9], idx[13])
        gBla(&v, idx[2], idx[6], idx[10], idx[14])
        gBla(&v, idx[3], idx[7], idx[11], idx[15])
        gBla(&v, idx[0], idx[5], idx[10], idx[15])
        gBla(&v, idx[1], idx[6], idx[11], idx[12])
        gBla(&v, idx[2], idx[7], idx[8], idx[13])
        gBla(&v, idx[3], idx[4], idx[9], idx[14])
    }
    private static func compressG(_ x: Block, _ y: Block,
                                  xorOld: Block? = nil) -> Block {
        var r = Block(repeating: 0, count: 128)
        for i in 0..<128 { r[i] = x[i] ^ y[i] }
        var z = r
        // rows
        for row in 0..<8 {
            var idx = (0..<16).map { row * 16 + $0 }
            var tmp = idx.map { z[$0] }
            roundP(&tmp, Array(0..<16))
            for (k, i) in idx.enumerated() { z[i] = tmp[k] }
            idx = []
        }
        // columns
        for col in 0..<8 {
            let idx = (0..<16).map { ($0 / 2) * 16 + col * 2 + ($0 % 2) }
            var tmp = idx.map { z[$0] }
            roundP(&tmp, Array(0..<16))
            for (k, i) in idx.enumerated() { z[i] = tmp[k] }
        }
        var out = Block(repeating: 0, count: 128)
        for i in 0..<128 {
            out[i] = z[i] ^ r[i] ^ (xorOld?[i] ?? 0)
        }
        return out
    }
    private static func blockFromData(_ data: Data) -> Block {
        var b = Block(repeating: 0, count: 128)
        let bytes = [UInt8](data)
        for i in 0..<128 {
            var w: UInt64 = 0
            for j in 0..<8 where i * 8 + j < bytes.count {
                w |= UInt64(bytes[i * 8 + j]) << (8 * j)
            }
            b[i] = w
        }
        return b
    }
    private static func dataFromBlock(_ b: Block) -> Data {
        var out = Data()
        for w in b {
            for j in 0..<8 { out.append(UInt8((w >> (8 * j)) & 0xff)) }
        }
        return out
    }
    private static func le32(_ v: Int) -> Data {
        var d = Data(); var x = UInt32(v)
        for _ in 0..<4 { d.append(UInt8(x & 0xff)); x >>= 8 }
        return d
    }

    /// p=1, outLen=32. memoryKiB/passes 为常见参数候选。
    static func derive(password: Data, salt: Data,
                       memoryKiB: Int, passes: Int) -> Data? {
        guard memoryKiB >= 8, memoryKiB <= 262_144,
              passes >= 1, passes <= 10, !salt.isEmpty else { return nil }
        let outLen = 32
        var h0input = Data()
        h0input.append(le32(1))            // parallelism
        h0input.append(le32(outLen))
        h0input.append(le32(memoryKiB))
        h0input.append(le32(passes))
        h0input.append(le32(0x13))         // version
        h0input.append(le32(2))            // Argon2id
        h0input.append(le32(password.count)); h0input.append(password)
        h0input.append(le32(salt.count)); h0input.append(salt)
        h0input.append(le32(0)); h0input.append(le32(0))
        let h0 = blake2b(h0input, outLen: 64)
        let segmentLength = max(4, memoryKiB / 4)
        let laneLength = segmentLength * 4
        var memory: [Block] = Array(
            repeating: Block(repeating: 0, count: 128), count: laneLength)
        for i in 0..<2 {
            var input = h0
            input.append(le32(i)); input.append(le32(0))
            memory[i] = blockFromData(hPrime(input, outLen: 1024))
        }
        for pass in 0..<passes {
            for slice in 0..<4 {
                // Argon2id: 首轮前两 slice 数据无关寻址
                let dataIndependent = pass == 0 && slice < 2
                var addressBlock = Block(repeating: 0, count: 128)
                var inputBlock = Block(repeating: 0, count: 128)
                if dataIndependent {
                    inputBlock[0] = UInt64(pass)
                    inputBlock[1] = 0 // lane
                    inputBlock[2] = UInt64(slice)
                    inputBlock[3] = UInt64(laneLength)
                    inputBlock[4] = UInt64(passes)
                    inputBlock[5] = 2
                }
                let startIndex = (pass == 0 && slice == 0) ? 2 : 0
                if dataIndependent && startIndex == 2 {
                    inputBlock[6] += 1
                    let zero = Block(repeating: 0, count: 128)
                    addressBlock = compressG(zero, compressG(zero, inputBlock))
                }
                for i in startIndex..<segmentLength {
                    let cur = slice * segmentLength + i
                    let prev = (cur + laneLength - 1) % laneLength
                    if dataIndependent && i % 128 == 0 {
                        inputBlock[6] += 1
                        let zero = Block(repeating: 0, count: 128)
                        addressBlock = compressG(
                            zero, compressG(zero, inputBlock))
                    }
                    let pseudo = dataIndependent
                        ? addressBlock[i % 128] : memory[prev][0]
                    let refArea: Int
                    if pass == 0 {
                        refArea = slice == 0 ? i - 1
                            : slice * segmentLength + i - 1
                    } else {
                        refArea = laneLength - segmentLength + i - 1
                    }
                    guard refArea > 0 else { continue }
                    var rel = UInt64(UInt32(truncatingIfNeeded: pseudo))
                    rel = (rel &* rel) >> 32
                    rel = UInt64(refArea - 1)
                        - ((UInt64(refArea) &* rel) >> 32)
                    let startPos = pass != 0
                        ? (slice == 3 ? 0 : (slice + 1) * segmentLength)
                        : 0
                    let ref = (startPos + Int(rel)) % laneLength
                    let old: Block? = pass == 0 ? nil : memory[cur]
                    memory[cur] = compressG(memory[prev], memory[ref],
                                            xorOld: old)
                }
            }
        }
        return hPrime(dataFromBlock(memory[laneLength - 1]),
                      outLen: outLen)
    }
}
