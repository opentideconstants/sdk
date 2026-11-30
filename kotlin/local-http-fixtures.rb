require "socket"
require "timeout"
require "tmpdir"

classpath, java = ARGV
root = File.expand_path("..", __dir__)
port = TCPServer.open("127.0.0.1", 0) { |socket| socket.addr[1] }
proxy_port = TCPServer.open("127.0.0.1", 0) { |socket| socket.addr[1] }
server = Process.spawn("python3", "-u", File.join(root, "conformance/server.py"),
    "--port", port.to_s, "--proxy-port", proxy_port.to_s, out: File::NULL, err: File::NULL)
begin
    Timeout.timeout(10) do
        loop do
            begin
                TCPSocket.open("127.0.0.1", port, &:close)
                break
            rescue Errno::ECONNREFUSED
                sleep 0.05
            end
        end
    end
    Dir.mktmpdir("otc-gradle-http-") do |cache|
        env = { "XDG_CACHE_HOME" => cache, "OPENTIDECONSTANTS_CACHE_DIR" => cache }
        Socket.open(:INET, :STREAM) do |unavailable|
            unavailable.bind(Socket.sockaddr_in(0, "127.0.0.1"))
            fixtures = %w[HttpTest HttpPublicTest HttpBootstrapTest RemoteCatalogTest CatalogPublicTest OfflinePublicIntegrationTest]
            fixtures.each do |name|
                puts "RUN #{name}"
                $stdout.flush
                urls = ["http://127.0.0.1:#{port}/good/"]
                urls << "http://127.0.0.1:#{unavailable.local_address.ip_port}/" if name == "OfflinePublicIntegrationTest"
                ok = system(env, java, "-cp", classpath, "org.opentideconstants.#{name}Kt", *urls, chdir: __dir__)
                abort "FAIL #{name}" unless ok
            end
        end
    end
ensure
    Process.kill("INT", server)
    Process.wait(server)
end
