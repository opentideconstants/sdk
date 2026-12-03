import Foundation
import CommonCrypto
internal struct SHA256 {
    // CommonCrypto's SHA-256: the same digest as the portable one it replaces, without its per-block allocations.
    private var context=CC_SHA256_CTX()
    init() { CC_SHA256_Init(&context) }
    mutating func update(_ data:Data) {
        data.withUnsafeBytes { (bytes:UnsafeRawBufferPointer) in
            guard var base=bytes.baseAddress else { return }
            var left=bytes.count
            while left>0 {
                let part=min(left,Int(Int32.max))
                _ = CC_SHA256_Update(&context,base,CC_LONG(part))
                base+=part;left-=part
            }
        }
    }
    mutating func finalize()->String {
        var digest=[UInt8](repeating:0,count:Int(CC_SHA256_DIGEST_LENGTH))
        _ = CC_SHA256_Final(&digest,&context)
        return digest.map { String(format:"%02x",$0) }.joined()
    }
    static func digest(_ data:Data)->String { var h=Self();h.update(data);return h.finalize() }
    static func file(_ url:URL)throws->String {
        guard let f=try? FileHandle(forReadingFrom:url) else { throw OpenTideConstantsError.io("cannot hash \(url.path)") };defer { try? f.close() }
        var h=Self()
        while try autoreleasepool(invoking: { ()throws->Bool in
            guard let data=try f.read(upToCount:1048576),!data.isEmpty else { return false }
            h.update(data)
            return true
        }) {}
        return h.finalize()
    }
}
