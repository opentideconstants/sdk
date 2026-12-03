import Foundation
import CZlib

// Native logical spans retain the existing parser and station cache above this seam.
internal protocol NativeSpanSource: AnyObject {
    func read(_ entry:IndexEntry)throws->Data
    func reopened()throws->any NativeSpanSource
    func close()
    /// Reads the uncached records of these entries ahead of the reads that need them, several at once. Best effort:
    /// a record it cannot read is read, and its error raised, by read.
    func prefetch(_ entries:[IndexEntry])
}

extension NativeSpanSource {
    func prefetch(_ entries:[IndexEntry]) {}
}

internal enum BGZF {
    struct Row:Sendable {
        let offset:UInt64
        let length:Int
        let sha256:String
        let compressedOffset:UInt64
        let compressedLength:Int
        let blockCount:Int
        let skip:Int
    }
    struct Block:Sendable { let compressed:UInt64;let logical:UInt64 }
    struct Binding:Sendable {
        let stamp:String
        let logicalName:String
        let logicalHash:String
        let logicalSize:Int64
        let archiveName:String
        let archiveSize:Int64
        let rows:[String:Row]
        fileprivate init(stamp:String,logicalName:String,logicalHash:String,logicalSize:Int64,archiveName:String,archiveSize:Int64,rows:[String:Row]) {
            self.stamp=stamp;self.logicalName=logicalName;self.logicalHash=logicalHash;self.logicalSize=logicalSize;self.archiveName=archiveName;self.archiveSize=archiveSize;self.rows=rows
        }
        func admit(_ entries:[IndexEntry],url:URL,digest:String,size:Int64)throws {
            guard url.lastPathComponent==logicalName,digest==logicalHash,size==logicalSize,entries.count==rows.count else { throw invalid("BGZF logical index identity differs") }
            var end:UInt64=0
            for entry in entries.sorted(by:{ $0.offset!<$1.offset! }) {
                guard let row=rows[entry.id],entry.offset==row.offset,entry.length==row.length,row.offset>=end else { throw invalid("BGZF station directory differs from index") }
                end=row.offset+UInt64(row.length)
            }
        }
    }
    static func invalid(_ message:String)->OpenTideConstantsError { .invalidRelease(message) }
    static func selected(_ rows:[String:String],stamp:String)->Bool {
        rows["OTC_\(stamp).station-index.json.gz"] != nil || rows["OTC_\(stamp).jsonl.gz.gzi"] != nil
    }
    static func bootstrap(_ stamp:String)->[String] {
        ["OTC_\(stamp).station-index.json.gz","OTC_\(stamp).index-v1.json.gz","OTC_\(stamp).jsonl.gz.gzi","OTC_\(stamp).meta.json"]
    }
    static func digest(_ bytes:Data)->String {
        var hash=SHA256()
        for start in stride(from:0,to:bytes.count,by:1048576) { hash.update(bytes.subdata(in:start..<min(start+1048576,bytes.count))) }
        return hash.finalize()
    }
    private static func u64(_ bytes:Data,_ offset:Int)throws->UInt64 {
        guard offset>=0,offset<=bytes.count-8 else { throw invalid("truncated GZI") }
        return (0..<8).reduce(UInt64(0)) { $0 | UInt64(bytes[offset+$1]) << ($1*8) }
    }
    static func blocks(_ bytes:Data,archiveSize:UInt64,logicalSize:UInt64)throws->[Block] {
        guard bytes.count>=8,(bytes.count-8)%16==0,try u64(bytes,0)==UInt64((bytes.count-8)/16) else { throw invalid("invalid GZI count") }
        var result=[Block(compressed:0,logical:0)]
        for offset in stride(from:8,to:bytes.count,by:16) {
            let physical=try u64(bytes,offset),logical=try u64(bytes,offset+8),previous=result.last!
            guard physical>previous.compressed,logical>previous.logical,physical<archiveSize,logical<logicalSize,logical-previous.logical<=65536 else { throw invalid("invalid GZI block bounds") }
            result.append(Block(compressed:physical,logical:logical))
        }
        return result
    }
    private static func hash(_ value:JSONValue)->String? {
        guard let text=value.string,matchesAnchored(text,count:64,body:{ (48...57).contains($0) || (97...102).contains($0) }) else { return nil };return text
    }
    /// The test of an anchored regular expression ^body{count}$ (count nil: ^(0|[1-9][0-9]*)$) without compiling one
    /// per call. As in NSRegularExpression, $ also matches before one line terminator at the end.
    static func matchesAnchored(_ text:String,count:Int?,body:(UInt8)->Bool={ (48...57).contains($0) })->Bool {
        var bytes=Array(text.utf8)
        for terminator in [[UInt8(13),10],[10],[13],[0xC2,0x85],[0xE2,0x80,0xA8],[0xE2,0x80,0xA9]] where bytes.count>=terminator.count && Array(bytes.suffix(terminator.count))==terminator {
            bytes.removeLast(terminator.count);break
        }
        guard !bytes.isEmpty,bytes.allSatisfy(body) else { return false }
        if let count { return bytes.count==count }
        return bytes.count==1 || bytes[0] != 48
    }
    static func binding(_ directory:JSONValue,indexHash:String,metaHash:String,rows manifest:[String:String],gzi:Data,stamp:String)throws->Binding {
        let logical="OTC_\(stamp).jsonl",archive=logical+".gz",gziName=archive+".gzi"
        let outer=Set(["index_version","datestamp","jsonl","jsonl_sha256","jsonl_size","bgzf","record_checksum_scope","provenance","stations"])
        guard Set(directory.object.keys)==outer,directory["index_version"].integer==1,directory["datestamp"].string==stamp,directory["jsonl"].string==logical,
              let logicalHash=hash(directory["jsonl_sha256"]),let logicalSize=directory["jsonl_size"].integer,logicalSize>0,
              directory["record_checksum_scope"].string=="Exact indexed native JSON record bytes, excludes one trailing LF; whole logical SHA includes all LF bytes.",
              directory["provenance"]["metadata_sha256"].string==metaHash,directory["provenance"]["existing_index_sha256"].string==indexHash else { throw invalid("BGZF directory identity differs") }
        let compressed=directory["bgzf"]
        guard Set(compressed.object.keys)==Set(["filename","sha256","bytes","gzi_filename","gzi_sha256"]),compressed["filename"].string==archive,compressed["sha256"].string==manifest[archive],compressed["gzi_filename"].string==gziName,compressed["gzi_sha256"].string==manifest[gziName],let archiveSize=compressed["bytes"].integer,archiveSize>0 else { throw invalid("BGZF archive binding differs") }
        let starts=try blocks(gzi,archiveSize:UInt64(archiveSize),logicalSize:UInt64(logicalSize))
        var result:[String:Row]=[:]
        for item in directory["stations"].array {
            guard Set(item.object.keys)==Set(["station_id","offset","length","sha256","bgzf_virtual_offset","compressed_offset","compressed_length","block_count"]),
                  let id=item["station_id"].string,result[id]==nil,let offset=item["offset"].integer,offset>=0,let length=item["length"].integer,length>0,offset<logicalSize,length<=logicalSize-offset,
                  let sha=hash(item["sha256"]),let physical=item["compressed_offset"].integer,physical>=0,let count=item["compressed_length"].integer,count>0,physical<archiveSize,count<=archiveSize-physical,
                  let blockCount=item["block_count"].integer,blockCount>0,blockCount<=Int64(starts.count),let virtualString=item["bgzf_virtual_offset"].string,matchesAnchored(virtualString,count:nil),let virtual=UInt64(virtualString) else { throw invalid("invalid BGZF station span") }
            var low=0,high=starts.count
            while low+1<high { let middle=(low+high)/2;if starts[middle].logical<=UInt64(offset) { low=middle } else { high=middle } }
            let first=starts[low],skip=UInt64(offset)-first.logical,last=low+Int(blockCount)
            guard first.compressed==UInt64(physical),skip<65536,virtual>>16==first.compressed,virtual & 65535==skip,last<=starts.count else { throw invalid("BGZF virtual offset differs from GZI") }
            let logicalEnd=UInt64(offset)+UInt64(length)
            let expectedEnd=last<starts.count ? starts[last].compressed:UInt64(archiveSize)-28
            guard UInt64(physical)+UInt64(count)==expectedEnd,logicalEnd<=((last<starts.count) ? starts[last].logical:UInt64(logicalSize)),logicalEnd>starts[last-1].logical else { throw invalid("BGZF compressed span differs from GZI") }
            result[id]=Row(offset:UInt64(offset),length:Int(length),sha256:sha,compressedOffset:UInt64(physical),compressedLength:Int(count),blockCount:Int(blockCount),skip:Int(skip))
        }
        guard case .array=directory["stations"],!result.isEmpty else { throw invalid("BGZF directory has no stations") }
        return Binding(stamp:stamp,logicalName:logical,logicalHash:logicalHash,logicalSize:logicalSize,archiveName:archive,archiveSize:archiveSize,rows:result)
    }
    static func record(_ compressed:Data,row:Row)throws->Data {
        var position=0,logical=Data(),members=0
        while position<compressed.count {
            guard position+18<=compressed.count,compressed[position]==31,compressed[position+1]==139,compressed[position+2]==8,compressed[position+3]==4 else { throw OpenTideConstantsError.checksumMismatch("invalid BGZF header") }
            let extra=Int(compressed[position+10]) | Int(compressed[position+11])<<8
            guard extra>=6,position+12+extra<=compressed.count else { throw OpenTideConstantsError.checksumMismatch("invalid BGZF extra field") }
            var cursor=position+12,memberSize:Int?
            while cursor<position+12+extra {
                guard cursor+4<=position+12+extra else { throw OpenTideConstantsError.checksumMismatch("invalid BGZF subfield") }
                let count=Int(compressed[cursor+2]) | Int(compressed[cursor+3])<<8
                guard cursor+4+count<=position+12+extra else { throw OpenTideConstantsError.checksumMismatch("invalid BGZF subfield length") }
                if compressed[cursor]==66,compressed[cursor+1]==67,count==2 {
                    guard memberSize==nil else { throw OpenTideConstantsError.checksumMismatch("duplicate BGZF size") }
                    memberSize=(Int(compressed[cursor+4]) | Int(compressed[cursor+5])<<8)+1
                }
                cursor+=4+count
            }
            guard let size=memberSize,size>=12+extra+8,size<=65536,position+size<=compressed.count else { throw OpenTideConstantsError.checksumMismatch("invalid BGZF member size") }
            let member=Data(compressed[position..<position+size])
            var stream=z_stream()
            guard inflateInit2_(&stream,31,ZLIB_VERSION,Int32(MemoryLayout<z_stream>.size))==Z_OK else { throw invalid("BGZF inflate initialization failed") }
            var output=[UInt8](repeating:0,count:65537)
            let status=member.withUnsafeBytes { bytes in
                stream.next_in=UnsafeMutablePointer(mutating:bytes.bindMemory(to:Bytef.self).baseAddress);stream.avail_in=uInt(member.count)
                return output.withUnsafeMutableBufferPointer { buffer in stream.next_out=buffer.baseAddress;stream.avail_out=uInt(buffer.count);return inflate(&stream,Z_FINISH) }
            }
            let outputCount=output.count-Int(stream.avail_out),remaining=stream.avail_in
            inflateEnd(&stream)
            guard status==Z_STREAM_END,remaining==0,outputCount<=65536 else { throw OpenTideConstantsError.checksumMismatch("invalid BGZF member or CRC") }
            logical.append(contentsOf:output.prefix(outputCount));position+=size;members+=1
            guard logical.count<=row.length+row.skip+65536 else { throw OpenTideConstantsError.checksumMismatch("BGZF decoded span exceeds record bound") }
        }
        guard members==row.blockCount,row.skip<=logical.count,row.length<=logical.count-row.skip else { throw OpenTideConstantsError.checksumMismatch("short BGZF logical span") }
        let bytes=Data(logical[row.skip..<row.skip+row.length])
        guard SHA256.digest(bytes)==row.sha256 else { throw OpenTideConstantsError.checksumMismatch("station record checksum mismatch") }
        return bytes
    }
    final class Source:NativeSpanSource,@unchecked Sendable {
        let binding:Binding
        let directory:URL
        let archiveURL:URL?
        let io:ClientIO
        let localArchive:URL?
        private let stateLock=NSLock()
        private var closed=false
        init(binding:Binding,directory:URL,archiveURL:URL?,localArchive:URL?,io:ClientIO) { self.binding=binding;self.directory=directory;self.archiveURL=archiveURL;self.localArchive=localArchive;self.io=io }
        func reopened()throws->any NativeSpanSource { Source(binding:binding,directory:directory,archiveURL:archiveURL,localArchive:localArchive,io:io) }
        func close() { stateLock.lock();closed=true;stateLock.unlock() }
        private func checkOpen()throws { stateLock.lock();defer { stateLock.unlock() };if closed { throw OpenTideConstantsError.io("the release is closed") } }
        private func cached(_ row:Row,path:URL)throws->Data? {
            guard FileManager.default.fileExists(atPath:path.path) else { return nil }
            let size=(try FileManager.default.attributesOfItem(atPath:path.path)[.size] as? NSNumber)?.int64Value
            guard size==Int64(row.length) else { throw OpenTideConstantsError.checksumMismatch("cached station record size mismatch") }
            let bytes=try Reader.read(path)
            guard SHA256.digest(bytes)==row.sha256 else { throw OpenTideConstantsError.checksumMismatch("cached station record checksum mismatch") }
            return bytes
        }
        private final class ResultBox:@unchecked Sendable {
            let lock=NSLock()
            var value:Result<Data,Error>?
            func set(_ value:Result<Data,Error>) { lock.lock();self.value=value;lock.unlock() }
            func get()->Result<Data,Error>? { lock.lock();defer { lock.unlock() };return value }
        }
        /// At most this many Range requests at once while records are read ahead.
        static let prefetchConcurrency=8
        func prefetch(_ entries:[IndexEntry]) {
            guard (try? checkOpen()) != nil,!io.offline,localArchive==nil,let archiveURL else { return }
            var rows:[Row]=[],seen=Set<String>()
            for entry in entries {
                guard let row=binding.rows[entry.id],entry.offset==row.offset,entry.length==row.length,seen.insert(row.sha256).inserted else { continue }
                if !FileManager.default.fileExists(atPath:recordPath(row).path) { rows.append(row) }
            }
            guard !rows.isEmpty else { return }
            let done=DispatchSemaphore(value:0),pending=rows
            let task=Task.detached { [self] in
                defer { done.signal() }
                guard let token=try? await io.cache.takeLock(directory) else { return }
                defer { io.cache.releaseLock(directory,token) }
                await withTaskGroup(of:Void.self) { group in
                    var next=0
                    while next<min(Self.prefetchConcurrency,pending.count) {
                        let row=pending[next];next+=1
                        group.addTask { [self] in await fetch(row,from:archiveURL) }
                    }
                    while await group.next() != nil {
                        guard next<pending.count else { continue }
                        let row=pending[next];next+=1
                        group.addTask { [self] in await fetch(row,from:archiveURL) }
                    }
                }
            }
            let waves=Double((rows.count+Self.prefetchConcurrency-1)/Self.prefetchConcurrency)
            if done.wait(timeout:.now()+(io.timeout*3+5)*waves) != .success { task.cancel() }
        }
        private func recordPath(_ row:Row)->URL { directory.appendingPathComponent("station-records").appendingPathComponent(row.sha256+".json") }
        private func fetch(_ row:Row,from archiveURL:URL)async {
            guard (try? checkOpen()) != nil,!Task.isCancelled else { return }
            let path=recordPath(row)
            if (try? cached(row,path:path)) != nil { return }
            guard let compressed=try? await HTTP.range(archiveURL,start:row.compressedOffset,length:row.compressedLength,total:binding.archiveSize,timeout:io.timeout,userAgent:io.userAgent,proxy:io.proxy,caFile:io.caFile),
                  let bytes=try? BGZF.record(compressed,row:row),(try? checkOpen()) != nil else { return }
            try? Cache.atomic(bytes,path)
        }
        func read(_ entry:IndexEntry)throws->Data {
            try checkOpen()
            guard let row=binding.rows[entry.id],entry.offset==row.offset,entry.length==row.length else { throw invalid("BGZF entry is not bound") }
            let path=directory.appendingPathComponent("station-records").appendingPathComponent(row.sha256+".json")
            do { if let bytes=try cached(row,path:path) { return bytes } }
            catch { if io.offline { throw error } }
            if let localArchive {
                let file=try FileHandle(forReadingFrom:localArchive);defer { try? file.close() }
                try file.seek(toOffset:row.compressedOffset)
                guard let bytes=try file.read(upToCount:row.compressedLength),bytes.count==row.compressedLength else { throw OpenTideConstantsError.checksumMismatch("short local BGZF span") }
                return try BGZF.record(bytes,row:row)
            }
            guard !io.offline,let archiveURL else { throw OpenTideConstantsError.offlineUnavailable("station record is not cached") }
            let result=ResultBox(),done=DispatchSemaphore(value:0)
            let task=Task.detached { [self] in
                do {
                    let token=try await io.cache.takeLock(directory)
                    defer { io.cache.releaseLock(directory,token) }
                    try checkOpen()
                    if let bytes=try? cached(row,path:path) { result.set(.success(bytes)) }
                    else {
                        let compressed=try await HTTP.range(archiveURL,start:row.compressedOffset,length:row.compressedLength,total:binding.archiveSize,timeout:io.timeout,userAgent:io.userAgent,proxy:io.proxy,caFile:io.caFile)
                        let bytes=try BGZF.record(compressed,row:row)
                        try checkOpen();try Cache.atomic(bytes,path);result.set(.success(bytes))
                    }
                } catch { result.set(.failure(error)) }
                done.signal()
            }
            guard done.wait(timeout:.now()+io.timeout*3+5) == .success else { task.cancel();throw OpenTideConstantsError.network("BGZF station request timed out") }
            try checkOpen()
            guard let value=result.get() else { throw OpenTideConstantsError.network("BGZF station request returned no data") }
            return try value.get()
        }
    }
}
