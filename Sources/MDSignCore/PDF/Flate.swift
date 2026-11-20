import CZlib
import Foundation

/// zlib-формат (RFC 1950) через системную zlib + PNG-предикторы.
enum Flate {
    private static let chunkSize = 64 * 1024

    /// Предел размера результата одной стадии распаковки (защита от «бомб»).
    static let maxOutput = 128 * 1024 * 1024

    static func decode(_ data: Data, limit: Int = maxOutput) throws -> Data {
        var strm = z_stream()
        guard inflateInit_(&strm, zlibVersion(), Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
            throw PDFError.malformed("inflateInit")
        }
        defer { inflateEnd(&strm) }

        var out = Data()
        var chunk = [UInt8](repeating: 0, count: chunkSize)
        var finished = false
        try data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            guard let base = raw.bindMemory(to: Bytef.self).baseAddress else { return }
            let total = raw.count
            var inPos = 0
            while true {
                if strm.avail_in == 0 && inPos < total {
                    let n = min(total - inPos, Int(UInt32.max))
                    strm.next_in = UnsafeMutablePointer(mutating: base + inPos)
                    strm.avail_in = uInt(n)
                    inPos += n
                }
                let status: Int32 = chunk.withUnsafeMutableBufferPointer { buf in
                    strm.next_out = buf.baseAddress
                    strm.avail_out = uInt(buf.count)
                    return inflate(&strm, Z_NO_FLUSH)
                }
                let produced = chunkSize - Int(strm.avail_out)
                if produced > limit - out.count { throw PDFError.malformed("Flate output too large") }
                out.append(contentsOf: chunk[0..<produced])
                if status == Z_STREAM_END { finished = true; return }
                // Z_OK: продолжаем; всё остальное (Z_BUF_ERROR на исчерпанном входе, Z_DATA_ERROR…) — конец.
                if status != Z_OK { return }
                if strm.avail_in == 0 && inPos >= total && strm.avail_out != 0 { return }
            }
        }
        // Усечённые/битые хвосты (Adler-32) в реальных PDF обычны: отдаём то, что удалось распаковать.
        if finished || !out.isEmpty { return out }
        throw PDFError.malformed("Flate")
    }

    static func encode(_ data: Data) -> Data {
        var destLen = compressBound(uLong(data.count))
        var out = [UInt8](repeating: 0, count: Int(destLen))
        let status: Int32 = data.withUnsafeBytes { raw in
            compress2(&out, &destLen, raw.bindMemory(to: Bytef.self).baseAddress, uLong(raw.count), Z_DEFAULT_COMPRESSION)
        }
        // Единственная причина отказа compress2 при достаточном буфере — нехватка памяти.
        precondition(status == Z_OK, "compress2 failed: \(status)")
        return Data(out[0..<Int(destLen)])
    }

    /// Обратное преобразование предиктора из /DecodeParms.
    static func applyPredictor(_ data: Data, parms: PDFDict) throws -> Data {
        let predictor = parms["Predictor"]?.intValue ?? 1
        switch predictor {
        case 1: return data
        case 2: throw PDFError.unsupportedFilter("Predictor 2")
        case 10...15: break
        default: throw PDFError.unsupportedFilter("Predictor \(predictor)")
        }
        let colors = parms["Colors"]?.intValue ?? 1
        let bpc = parms["BitsPerComponent"]?.intValue ?? 8
        let columns = parms["Columns"]?.intValue ?? 1
        guard colors > 0, colors <= 64, bpc > 0, bpc <= 16, columns > 0, columns <= 1 << 24 else {
            throw PDFError.malformed("DecodeParms")
        }
        let rowBytes = (colors * bpc * columns + 7) / 8
        let bpp = max(1, (colors * bpc + 7) / 8)
        let src = [UInt8](data)
        var out = [UInt8]()
        out.reserveCapacity(src.count)
        // No row is longer than the input; /Colors · /BitsPerComponent · /Columns alone may ask for 2 GiB.
        var prev = [UInt8](repeating: 0, count: min(rowBytes, src.count))
        var pos = 0
        while pos < src.count {
            let filter = src[pos]
            let n = min(rowBytes, src.count - pos - 1)
            if n <= 0 { break }
            var cur = Array(src[(pos + 1)..<(pos + 1 + n)])
            switch filter {
            case 0: break
            case 1:
                for i in bpp..<max(bpp, n) { cur[i] = cur[i] &+ cur[i - bpp] }
            case 2:
                for i in 0..<n { cur[i] = cur[i] &+ prev[i] }
            case 3:
                for i in 0..<n {
                    let a = i >= bpp ? Int(cur[i - bpp]) : 0
                    cur[i] = cur[i] &+ UInt8((a + Int(prev[i])) / 2)
                }
            case 4:
                for i in 0..<n {
                    let a = i >= bpp ? Int(cur[i - bpp]) : 0
                    let b = Int(prev[i])
                    let c = i >= bpp ? Int(prev[i - bpp]) : 0
                    let p = a + b - c
                    let pa = abs(p - a), pb = abs(p - b), pc = abs(p - c)
                    let pred = (pa <= pb && pa <= pc) ? a : (pb <= pc ? b : c)
                    cur[i] = cur[i] &+ UInt8(pred)
                }
            default:
                throw PDFError.malformed("PNG filter type \(filter)")
            }
            out.append(contentsOf: cur)
            for i in 0..<n { prev[i] = cur[i] }
            pos += 1 + n
        }
        return Data(out)
    }
}
