#!/usr/bin/env ruby
require "json"
require "open3"
require "openssl"
require "socket"
require "fileutils"
require "timeout"
require "shellwords"
require "uri"

# Exercises only transport prerequisites; no SDK conformance replies are supplied.
adb, serial, dex, evidence = ARGV
abort "usage: transport_probe.rb ADB SERIAL DEX_JAR EVIDENCE_DIRECTORY" unless evidence
FileUtils.mkdir_p(evidence)
records = []
command = lambda do |*args|
    stdout, stderr, status = Open3.capture3(adb, "-s", serial, *args)
    records << { argv: [adb, "-s", serial, *args], stdout: stdout, stderr: stderr, exit: status.exitstatus }
    raise "adb command failed: #{args.inspect}: #{stderr}" unless status.success?
    stdout.strip
end

key = OpenSSL::PKey::RSA.new(2048)
certificate = OpenSSL::X509::Certificate.new
certificate.version = 2
certificate.serial = 1
certificate.subject = OpenSSL::X509::Name.parse("/CN=localhost")
certificate.issuer = certificate.subject
certificate.public_key = key.public_key
certificate.not_before = Time.now - 60
certificate.not_after = Time.now + 3600
extension = OpenSSL::X509::ExtensionFactory.new
extension.subject_certificate = certificate
extension.issuer_certificate = certificate
certificate.add_extension(extension.create_extension("basicConstraints", "CA:TRUE", true))
certificate.add_extension(extension.create_extension("subjectAltName", "IP:127.0.0.1,DNS:localhost"))
certificate.sign(key, OpenSSL::Digest.new("SHA256"))
ca_file = File.join(evidence, "ca.pem")
File.write(ca_file, certificate.to_pem)
tls_context = OpenSSL::SSL::SSLContext.new
tls_context.cert = certificate
tls_context.key = key
plain = TCPServer.new("127.0.0.1", 0)
tls_socket = TCPServer.new("127.0.0.1", 0)
tls = OpenSSL::SSL::SSLServer.new(tls_socket, tls_context)
proxy = TCPServer.new("127.0.0.1", 0)
ports = [plain.addr[1], tls_socket.addr[1], proxy.addr[1]]
requests = Queue.new
threads = [plain, tls, proxy].each_with_index.map do |server, index|
    Thread.new do
        loop do
            socket = server.accept
            request = socket.gets
            while (line = socket.gets) && line != "\r\n"
            end
            requests << { kind: %w[plain tls proxy][index], request: request }
            if index == 2
                destination = URI(request.split.fetch(1))
                raise "unexpected proxy target" unless destination.host == "otc.invalid" && destination.port == ports[0]
                TCPSocket.open("127.0.0.1", destination.port) do |upstream|
                    upstream.write("GET #{destination.request_uri} HTTP/1.1\r\nHost: otc.invalid\r\nConnection: close\r\n\r\n")
                    IO.copy_stream(upstream, socket)
                end
                socket.close
                next
            end
            body = "transport-#{index}"
            socket.write("HTTP/1.1 200 OK\r\nContent-Length: #{body.bytesize}\r\nConnection: close\r\n\r\n#{body}")
            socket.close
        end
    rescue IOError, Errno::EBADF, OpenSSL::SSL::SSLError
        # The enclosing ensure closes the local fixture servers.
    end
end

begin
    command.call("shell", "mkdir", "-p", "/data/local/tmp/otc-transport-probe/case-a/cache", "/data/local/tmp/otc-transport-probe/case-a/tmp", "/data/local/tmp/otc-transport-probe/case-b/cache", "/data/local/tmp/otc-transport-probe/case-b/tmp")
    command.call("push", dex, "/data/local/tmp/otc-transport-probe/transport.jar")
    command.call("push", ca_file, "/data/local/tmp/otc-transport-probe/ca.pem")
    ports.each { |port| command.call("reverse", "tcp:#{port}", "tcp:#{port}") }
    boot_environment = %w[BOOTCLASSPATH DEX2OATBOOTCLASSPATH ANDROID_ROOT ANDROID_DATA ANDROID_ART_ROOT ANDROID_I18N_ROOT ANDROID_TZDATA_ROOT ANDROID_RUNTIME_ROOT].filter_map do |name|
        value = command.call("shell", "printenv", name) rescue ""
        "#{name}=#{value}" unless value.empty?
    end
    replies = []
    sessions = [
        ["case-a", [
            { id: "stdio-env", file: "/data/local/tmp/otc-transport-probe/case-a/cache/value", value: "persisted" },
            { id: "cleartext", url: "http://127.0.0.1:#{ports[0]}/plain" },
            { id: "tls-ca", url: "https://127.0.0.1:#{ports[1]}/tls", ca: "/data/local/tmp/otc-transport-probe/ca.pem" },
            { id: "proxy-alias", url: "http://otc.invalid:#{ports[0]}/alias", proxyPort: ports[2] }
        ]],
        ["case-a", [{ id: "restart", file: "/data/local/tmp/otc-transport-probe/case-a/cache/value" }]],
        ["case-b", [{ id: "isolated-case", file: "/data/local/tmp/otc-transport-probe/case-b/cache/value", value: "different" }]]
    ]
    sessions.each do |case_name, messages|
        env_values = boot_environment + [
            "CLASSPATH=/data/local/tmp/otc-transport-probe/transport.jar", "PATH=/system/bin",
            "HOME=/data/local/tmp/otc-transport-probe/#{case_name}",
            "XDG_CACHE_HOME=/data/local/tmp/otc-transport-probe/#{case_name}/cache",
            "TMPDIR=/data/local/tmp/otc-transport-probe/#{case_name}/tmp", "OTC_PROBE_VALUE=space ' quote $ dollar"
        ]
        remote = ["env", "OTC_PROBE_UNWANTED=must-not-leak", "env", "-i", *env_values, "app_process", "/system/bin", "org.opentideconstants.conformance.Transport"].shelljoin
        stdout, stderr, status = Open3.popen3({ "OTC_PROBE_UNWANTED" => "must-not-leak" }, adb, "-s", serial, "shell", remote, pgroup: true) do |input, output, errors, child|
            output_reader = Thread.new { output.read }
            error_reader = Thread.new { errors.read }
            begin
                Timeout.timeout(40) do
                    input.write(messages.map { |message| JSON.generate(message) + "\n" }.join)
                    input.close
                    [output_reader.value, error_reader.value, child.value]
                end
            rescue Timeout::Error
                begin
                    Process.kill("KILL", -child.pid)
                rescue Errno::ESRCH
                    # The owned process group already exited at the deadline.
                end
                child.value
                output_reader.value
                error_reader.value
                raise Timeout::Error, "ART process exceeded 40-second deadline"
            end
        end
        records << { argv: [adb, "-s", serial, "shell", remote], stdout: stdout, stderr: stderr, exit: status.exitstatus }
        raise "ART process failed: #{stderr}" unless status.success?
        actual = stdout.lines.map { |line| JSON.parse(line) }
        raise "wrong reply count" unless actual.length == messages.length
        actual.zip(messages).each do |reply, message|
            raise "wrong request ID" unless reply.fetch("id") == message.fetch(:id)
            raise "not ART" unless reply.fetch("vm") == "Dalvik"
            raise "environment quoting changed" unless reply.fetch("environment") == "space ' quote $ dollar"
            raise "environment was inherited" unless reply.fetch("unwanted").nil?
            raise "wrong case directory" unless reply.fetch("home") == "/data/local/tmp/otc-transport-probe/#{case_name}"
            if message[:url]
                expected_body = { "cleartext" => "transport-0", "tls-ca" => "transport-1", "proxy-alias" => "transport-0" }.fetch(message[:id])
                raise "HTTP values differ" unless reply.fetch("status") == 200 && reply.fetch("body") == expected_body
            else
                expected_file = message[:id] == "isolated-case" ? "different" : "persisted"
                raise "file/restart values differ" unless reply.fetch("fileValue") == expected_file
            end
        end
        replies.concat(actual)
    end
    captured = []
    captured << requests.pop until requests.empty?
    raise "proxy did not receive alias" unless captured.any? { |request| request[:kind] == "proxy" && request[:request].include?("http://otc.invalid:") }
    File.write(File.join(evidence, "RESULT.json"), JSON.pretty_generate({ result: "PASS", serial: serial, sdk: command.call("shell", "getprop", "ro.build.version.sdk"), abi: command.call("shell", "getprop", "ro.product.cpu.abi"), replies: replies, requests: captured, records: records }))
    puts "PASS #{serial}: six actual ART replies; stdio, isolated env, HTTP, TLS CA, reversed proxy alias, restart and per-case files"
rescue StandardError => error
    File.write(File.join(evidence, "RESULT.json"), JSON.pretty_generate({ result: "FAIL", error: error.message, records: records }))
    warn "FAIL #{serial}: #{error.message}"
    exit 1
ensure
    ports.each { |port| Open3.capture3(adb, "-s", serial, "reverse", "--remove", "tcp:#{port}") }
    [plain, tls_socket, proxy].each(&:close)
    threads.each(&:kill)
end
