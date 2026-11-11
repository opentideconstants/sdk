import XCTest
@testable import OpenTideConstants

final class HTTPRangeRetryTests:XCTestCase {
    private final class Fixture {
        let process=Process(),input=Pipe(),output=Pipe()
        let url:URL
        init(_ fault:String)throws {
            process.executableURL=URL(fileURLWithPath:"/usr/bin/ruby")
            process.arguments=["-e",#"""
require 'socket'
require 'openssl'
server = TCPServer.new('127.0.0.1', 0)
port = server.addr[1]
fault = ARGV.fetch(0)
if fault == 'tls'
    key = OpenSSL::PKey::RSA.new(2048)
    certificate = OpenSSL::X509::Certificate.new
    certificate.version = 2
    certificate.serial = 1
    certificate.subject = certificate.issuer = OpenSSL::X509::Name.parse('/CN=localhost')
    certificate.public_key = key.public_key
    certificate.not_before = Time.now - 60
    certificate.not_after = Time.now + 60
    certificate.sign(key, OpenSSL::Digest::SHA256.new)
    context = OpenSSL::SSL::SSLContext.new
    context.cert = certificate
    context.key = key
end
requests = 0
thread = Thread.new do
    loop do
        client = server.accept
        requests += 1
        begin
            if context
                client = OpenSSL::SSL::SSLSocket.new(client, context)
                client.sync_close = true
                client.accept
            end
            client.gets
            while (line = client.gets) && line != "\r\n"
            end
            if fault == 'redirect'
                client.write("HTTP/1.1 302 Found\r\nLocation: /loop\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")
            else
                status = fault == 'status' ? '200 OK' : '206 Partial Content'
                range = fault == 'bounds' ? 'bytes 1-6/6' : 'bytes 0-5/6'
                client.write("HTTP/1.1 #{status}\r\nContent-Length: 6\r\nContent-Range: #{range}\r\nConnection: close\r\n\r\n")
                short = fault == 'alwaysshort' || (fault == 'short' && requests == 1)
                client.write(short ? 'abc' : 'abcdef')
            end
        rescue IOError, SystemCallError, OpenSSL::SSL::SSLError
        ensure
            client.close
        end
    end
end
puts "#{fault == 'tls' ? 'https' : 'http'}://127.0.0.1:#{port}/range"
STDOUT.flush
STDIN.read
thread.kill
thread.join
server.close
puts requests
"""#,fault]
            process.standardInput=input;process.standardOutput=output
            try process.run()
            let ready=String(decoding:output.fileHandleForReading.availableData,as:UTF8.self).trimmingCharacters(in:.whitespacesAndNewlines)
            url=try XCTUnwrap(URL(string:ready))
        }
        func finish()throws->Int {
            try input.fileHandleForWriting.close()
            process.waitUntilExit()
            XCTAssertEqual(process.terminationStatus,0)
            let count=String(decoding:output.fileHandleForReading.readDataToEndOfFile(),as:UTF8.self).trimmingCharacters(in:.whitespacesAndNewlines)
            return try XCTUnwrap(Int(count))
        }
        deinit { if process.isRunning { try? input.fileHandleForWriting.close();process.waitUntilExit() } }
    }
    func testRangeRetriesConnectionLoss()async throws {
        let fixture=try Fixture("short")
        let bytes=try await HTTP.range(fixture.url,start:0,length:6,total:6,timeout:2,userAgent:nil)
        XCTAssertEqual(bytes,Data("abcdef".utf8))
        XCTAssertEqual(try fixture.finish(),2)
    }
    func testRangeConnectionLossExhaustsThreeAttempts()async throws {
        let fixture=try Fixture("alwaysshort")
        do { _=try await HTTP.range(fixture.url,start:0,length:6,total:6,timeout:2,userAgent:nil);XCTFail("truncated response must fail") }
        catch let error as OpenTideConstantsError { XCTAssertEqual(error.code,"network") }
        XCTAssertEqual(try fixture.finish(),3)
    }
    func testRangeDoesNotRetryAdmissionRedirectOrTLSFailures()async throws {
        for (fault,requests) in [("status",1),("bounds",1),("redirect",6),("tls",1)] {
            let fixture=try Fixture(fault)
            do { _=try await HTTP.range(fixture.url,start:0,length:6,total:6,timeout:2,userAgent:nil);XCTFail("\(fault) must fail") }
            catch let error as OpenTideConstantsError { XCTAssertEqual(error.code,"network") }
            XCTAssertEqual(try fixture.finish(),requests,fault)
        }
    }
}
