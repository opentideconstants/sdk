require "net/http"
require "openssl"
require "uri"
require "digest"
require "time"

class OpenTideConstants
    # Net::HTTP with the SDK's rules: timeouts, three attempts with
    # backoff on connection errors, 5xx and 429 (honouring Retry-After up to
    # 60 s), never a retry on 404, proxies from the option or the environment,
    # a custom CA, and the SDK User-Agent. No telemetry, no query parameters.
    class HTTP
        ATTEMPTS = 3
        BACKOFF = [1, 2, 4].freeze
        MAX_RETRY_AFTER = 60
        CONNECT_TIMEOUT = 10
        READ_TIMEOUT = 60
        # Several compressed spans in one request: at most this many ranges and
        # bytes per request, and at most this many single-range requests at
        # once when a multi-range request gets no multipart/byteranges answer.
        MULTI_RANGE_MAX = 64
        MULTI_RANGE_MAX_BYTES = 4 << 20
        RANGE_CONCURRENCY = 8
        TIMEOUT_MIN = 0.001 # the range of the timeout option, in every SDK
        TIMEOUT_MAX = 1e6
        USER_AGENT = "opentideconstants-ruby/#{VERSION} (+https://opentideconstants.org)".freeze
        NETWORK_ERRORS = [SocketError, SystemCallError, IOError, EOFError, Timeout::Error, OpenSSL::SSL::SSLError,
                          Net::ProtocolError, Net::OpenTimeout, Net::ReadTimeout, Net::HTTPBadResponse,
                          Net::HTTPHeaderSyntaxError, Zlib::Error].freeze

        # The result of one GET: status, headers we use, and (for a 200 to a
        # file) the size and SHA-256 of the decoded body.
        Response = Struct.new(:status, :etag, :body, :size, :sha256, keyword_init: true)

        # A local file that a body is written to cannot be written. It is not a
        # network error: it is not retried, and the caller turns it into a
        # cache or io error. #cause is the system error.
        class SinkError < StandardError; end

        # An absolute http or https URL, or
        # InvalidArgumentError.
        def self.check_url!(value, name)
            uri = URI(value)
            raise URI::InvalidURIError, "not absolute" unless %w[http https].include?(uri.scheme) && uri.host && !uri.host.empty?
            uri
        rescue URI::Error, ArgumentError => e
            # no user or password in the message, also where the URI error quotes the value
            shown = Redact.url(value)
            raise InvalidArgumentError, "#{name} must be an absolute http or https URL, not #{shown.inspect} " \
                                        "(#{value.is_a?(String) ? e.message.gsub(value, shown) : e.message})"
        end

        def self.validate_proxy_argument(proxy)
            resolved = proxy && HTTP.check_url!(proxy, "proxy")
            # Net::HTTP speaks plain HTTP to every proxy: an https:// proxy would get plaintext. Refuse it here,
            # not at the first request. A CONNECT tunnel through an http:// proxy is still TLS end to end.
            if resolved&.scheme == "https"
                raise InvalidArgumentError, "proxy: Net::HTTP cannot use TLS to a proxy; use an http:// proxy, not #{proxy.inspect}"
            end
            resolved
        end

        def initialize(timeout: nil, proxy: nil, ca_file: nil, user_agent: nil, logger: nil, sleeper: nil)
            @open_timeout = timeout || CONNECT_TIMEOUT
            @read_timeout = timeout || READ_TIMEOUT
            @proxy = HTTP.validate_proxy_argument(proxy)
            # A ca_file, else SSL_CERT_FILE, that does not exist or cannot be read is io, at construction:
            # never retried, never a reason to fall back to the cache.
            what = "ca_file"
            if ca_file.nil? && !ENV["SSL_CERT_FILE"].to_s.empty?
                ca_file = ENV["SSL_CERT_FILE"]
                what = "SSL_CERT_FILE"
            end
            if ca_file && !(File.file?(ca_file) && File.readable?(ca_file))
                raise FileError.new("#{what} #{ca_file} does not exist or cannot be read", path: ca_file)
            end
            @ca_file = ca_file
            @user_agent = user_agent ? "#{USER_AGENT} #{user_agent}" : USER_AGENT
            @logger = logger
            @sleeper = sleeper || ->(s) { sleep(s) }
        end

        # GET into memory. Returns a Response (status 200, 304 or 404); raises
        # NetworkError for anything else after the retries.
        def get(url, etag: nil)
            request(url, etag: etag) do |res|
                body = +""
                res.read_body { |chunk| body << chunk }
                Response.new(status: 200, etag: res["etag"], body: body, size: body.bytesize,
                             sha256: Digest::SHA256.hexdigest(body))
            end
        end

        # GET into a file at path (created or truncated). Returns a Response
        # with the size and SHA-256 of the decoded bytes written.
        def get_to_file(url, path)
            request(url) do |res|
                digest = Digest::SHA256.new
                size = 0
                # Only the file operations are local errors; a failure while the
                # body is read stays a network error.
                f = sink(path) { File.open(path, "wb") }
                begin
                    res.read_body do |chunk|
                        sink(path) { f.write(chunk) }
                        digest << chunk
                        size += chunk.bytesize
                    end
                    # the close is a local file operation too: a failure there is not network
                    sink(path) do
                        f.flush
                        f.fsync
                        f.close
                    end
                ensure
                    begin
                        f.close unless f.closed?
                    rescue SystemCallError, IOError
                        nil # the read or write already failed; that error is the one to report
                    end
                end
                Response.new(status: 200, etag: res["etag"], size: size, sha256: digest.hexdigest)
            end
        end

        # A station span is admitted from its headers before reading bytes.
        def get_range(url, offset, length, total)
            response = request(url, range: [offset, length, total]) do |res|
                body = +"".b
                res.read_body do |chunk|
                    if body.bytesize + chunk.bytesize > length
                        raise NetworkError.new("#{url}: Range body exceeds #{length} bytes", url: url, status: 206)
                    end
                    body << chunk
                end
                check_length!(URI(url), length, body.bytesize)
                Response.new(status: 206, body: body, size: body.bytesize)
            end
            unless response.status == 206
                raise NetworkError.new("#{url}: HTTP #{response.status} for Range", url: url, status: response.status)
            end
            response.body
        end

        # Several bounded immutable compressed spans: {start => bytes} for every
        # [start, length] asked for. Spans go in multi-range requests of at most
        # MULTI_RANGE_MAX ranges and MULTI_RANGE_MAX_BYTES bytes. A span that a
        # multi-range answer does not cover (the server sent 200, one part, or
        # ignored the request) is read with its own Range request, at most
        # RANGE_CONCURRENCY at once. Any failure is raised; nothing is partial.
        def get_ranges(url, spans, total)
            spans = spans.uniq.sort
            if spans.any? { |s, n| s.negative? || n <= 0 || s + n > total } || spans.each_cons(2).any? { |a, b| a[0] + a[1] > b[0] }
                raise InvalidArgumentError, "invalid compressed Range bounds"
            end
            groups = []
            spans.each do |span|
                groups << [] if groups.empty? || groups.last.size == MULTI_RANGE_MAX ||
                                groups.last.sum { |_, n| n } + span[1] > MULTI_RANGE_MAX_BYTES
                groups.last << span
            end
            out = {}
            missing = []
            groups.each do |group|
                next missing.concat(group) if group.size == 1
                parts = multi_range(url, group, total)
                group.each do |s, n|
                    part = parts.find { |p, data| p <= s && s + n <= p + data.bytesize }
                    part ? out[s] = part[1].byteslice(s - part[0], n) : missing << [s, n]
                end
            end
            out.merge!(ranges_alone(url, missing, total))
        end

        # [start, bytes] parts of a multipart/byteranges body; ArgumentError
        # when it is not one.
        def self.multipart_byteranges(body, content_type, total)
            m = /boundary=(?:"([^"]+)"|([^;\s]+))/i.match(content_type.to_s)
            raise ArgumentError, "no multipart boundary" unless m
            delimiter = "--#{m[1] || m[2]}".b
            body = body.b
            position = body.index(delimiter) or raise ArgumentError, "no multipart delimiter"
            parts = []
            loop do
                position += delimiter.bytesize
                return parts if body.byteslice(position, 2) == "--"
                start = body.index("\r\n", position)
                finish = start && body.index("\r\n\r\n", start)
                raise ArgumentError, "truncated multipart headers" unless finish
                headers = body.byteslice(start + 2, finish - start - 2).split("\r\n").to_h do |line|
                    name, value = line.split(":", 2)
                    [name.to_s.strip.downcase, value.to_s.strip]
                end
                span = content_range(headers["content-range"], total) or raise ArgumentError, "a multipart part has no valid Content-Range"
                data = body.byteslice(finish + 4, span[1]).to_s
                position = finish + 4 + span[1]
                unless data.bytesize == span[1] && body.byteslice(position, 2) == "\r\n" &&
                       body.byteslice(position + 2, delimiter.bytesize) == delimiter
                    raise ArgumentError, "a multipart part is truncated"
                end
                parts << [span[0], data]
                position += 2
            end
        end

        # [start, length] of a Content-Range "bytes a-b/total", or nil.
        def self.content_range(value, total)
            m = %r{\A\s*bytes\s+([0-9]+)-([0-9]+)/([0-9]+)\s*\z}.match(value.to_s)
            return nil unless m && m[3].to_i == total && m[2].to_i >= m[1].to_i && m[2].to_i < total
            [m[1].to_i, m[2].to_i - m[1].to_i + 1]
        end

        private

        # The parts of one multi-range answer: [[start, bytes]], or [] when the
        # server did not answer 206, or sent more bytes than the spans and
        # their part headers need (a server that merged them with the bytes
        # between): the caller then reads each span alone.
        def multi_range(url, group, total)
            header = "bytes=" + group.map { |s, n| "#{s}-#{s + n - 1}" }.join(",")
            limit = group.sum { |_, n| n } + 256 * group.size + 1024
            response = catch(:oversized) do
                request(url, multi: header) do |res|
                    body = +"".b
                    res.read_body do |chunk|
                        throw :oversized if body.bytesize + chunk.bytesize > limit
                        body << chunk
                    end
                    check_length!(URI(url), expected_length(URI(url), res), body.bytesize)
                    [res["content-type"].to_s, res["content-range"], body]
                end
            end
            return [] unless response.is_a?(Array)
            content_type, content_range, body = response
            unless content_type.downcase.start_with?("multipart/byteranges")
                span = HTTP.content_range(content_range, total)
                raise NetworkError.new("#{url}: invalid multi-range response", url: url, status: 206) unless span && span[1] == body.bytesize
                return [[span[0], body]]
            end
            begin
                HTTP.multipart_byteranges(body, content_type, total)
            rescue ArgumentError => e
                raise NetworkError.new("#{url}: invalid multipart/byteranges response (#{e.message})", url: url, status: 206)
            end
        end

        # {start => bytes} of single-range requests, at most RANGE_CONCURRENCY
        # at once. The first failure is raised once every request has ended.
        def ranges_alone(url, spans, total)
            return {} if spans.empty?
            return { spans[0][0] => get_range(url, spans[0][0], spans[0][1], total) } if spans.size == 1
            queue = Queue.new
            spans.each { |span| queue << span }
            queue.close
            threads = Array.new([RANGE_CONCURRENCY, spans.size].min) do
                Thread.new do
                    Thread.current.report_on_exception = false
                    got = {}
                    while (span = queue.pop)
                        got[span[0]] = get_range(url, span[0], span[1], total)
                    end
                    got
                rescue Exception # rubocop:disable Lint/RescueException
                    queue.clear
                    raise
                end
            end
            threads.each { |t| t.join rescue nil } # rubocop:disable Style/RescueModifier
            threads.each_with_object({}) { |t, out| out.merge!(t.value) }
        end

        # Runs one local file operation on path; a system error becomes SinkError.
        def sink(path)
            yield
        rescue SystemCallError, IOError => e
            raise SinkError, "cannot write #{path}: #{e.message}"
        end

        # A certificate that does not verify does not get better on a retry.
        def tls_verify_failure?(e)
            e.is_a?(OpenSSL::SSL::SSLError) && e.message.include?("certificate verify failed")
        end

        REDIRECTS = [301, 302, 303, 307, 308].freeze
        MAX_REDIRECTS = 5

        # Sends the GET with the retries of, following up to 5 redirects.
        # Each attempt is independent: no state is kept on the
        # instance, so one HTTP can serve several threads.
        def request(url, etag: nil, range: nil, multi: nil, &on_ok)
            uri = URI(url)
            # decided by the URL asked for, not the redirect hop: a CDN may send the .gz
            # from a URL with no suffix
            keep_gz = uri.path.end_with?(".gz")
            attempt = 0
            redirects = 0
            loop do
                attempt += 1
                wait = nil
                cause = nil
                begin
                    kind, value, retry_wait = once(uri, etag, keep_gz, range, multi, &on_ok)
                    return value if kind == :ok
                    if kind == :redirect
                        redirects += 1
                        uri = follow(uri, value, url, redirects)
                        attempt = 0
                        next
                    end
                    status = value
                    return Response.new(status: status) if [304, 404].include?(status)
                    err = NetworkError.new("GET #{uri}: HTTP #{status}", url: uri.to_s, status: status)
                    raise err unless status >= 500 || status == 429
                    wait = retry_wait
                rescue NetworkError, SinkError
                    raise
                rescue *NETWORK_ERRORS => e
                    if tls_verify_failure?(e)
                        raise NetworkError.new("GET #{uri}: the server's TLS certificate does not verify (#{e.message}); " \
                                               "check ca_file or SSL_CERT_FILE", url: uri.to_s, status: nil), cause: e
                    end
                    err = NetworkError.new("GET #{uri}: #{e.class}: #{e.message}", url: uri.to_s, status: nil)
                    cause = e
                end
                if attempt >= ATTEMPTS
                    raise err, cause: cause if cause
                    raise err
                end
                wait ||= BACKOFF[attempt - 1]
                @logger&.warn("opentideconstants: #{err.message}; retry in #{wait} s")
                @sleeper.call(wait)
            end
        end

        # The URI a redirect goes to, or NetworkError: a 6th redirect, a
        # missing or bad Location, a scheme other than http or https, no host,
        # or a redirect from https to http.
        def follow(from, location, url, count)
            raise NetworkError.new("GET #{url}: more than #{MAX_REDIRECTS} redirects", url: url, status: nil) if count > MAX_REDIRECTS
            if location.nil? || location.strip.empty?
                raise NetworkError.new("GET #{from}: a redirect with no Location", url: url, status: nil)
            end
            to = from + location.strip
            unless %w[http https].include?(to.scheme)
                raise NetworkError.new("GET #{from}: a redirect to #{to} is not http or https", url: url, status: nil)
            end
            # a Location such as "https:" or "//:8080/x" has no host: Net::HTTP would connect to localhost.
            # Check the Location itself too: the uri gem in Ruby 3.0 keeps the base host when it resolves "//:8080/x".
            own = URI.parse(location.strip)
            own_authority = own.scheme || location.strip.start_with?("//")
            if to.host.nil? || to.host.empty? || (own_authority && (own.host.nil? || own.host.empty?))
                raise NetworkError.new("GET #{from}: a redirect to #{location.strip.inspect} has no host", url: url, status: nil)
            end
            if from.scheme == "https" && to.scheme == "http"
                raise NetworkError.new("GET #{from}: a redirect from https to http (#{to}) is not followed", url: url, status: nil)
            end
            to
        rescue URI::Error => e
            raise NetworkError.new("GET #{from}: a redirect to a bad Location #{location.inspect} (#{e.message})", url: url, status: nil)
        end

        # One request: [:ok, the block's value] for a 200, [:redirect, the
        # Location], or [:status, the code, the Retry-After wait or nil].
        def once(uri, etag, keep_gz, range = nil, multi = nil)
            http = connection(uri)
            http.start do |conn|
                req = Net::HTTP::Get.new(uri)
                req["User-Agent"] = @user_agent
                req["If-None-Match"] = etag if etag
                # A .gz file is kept as it is sent: its SHA-256 is over the gzip
                # bytes, also when a server adds Content-Encoding: gzip.
                req["Accept-Encoding"] = "identity" if keep_gz || range
                req["Range"] = "bytes=#{range[0]}-#{range[0] + range[1] - 1}" if range
                if multi
                    req["Range"] = multi
                    req["Accept-Encoding"] = "identity"
                end
                conn.request(req) do |res|
                    code = res.code.to_i
                    if multi && code == 206
                        unless ["", "identity"].include?(res["content-encoding"].to_s.strip.downcase)
                            raise NetworkError.new("#{uri}: invalid HTTP 206 multi-range response", url: uri.to_s, status: code)
                        end
                        return [:ok, yield(res)]
                    elsif multi && !(REDIRECTS.include?(code) || code == 429 || code >= 500)
                        # not a multi-range answer, left unread: the caller reads each span alone
                        return [:ok, nil]
                    end
                    if range && (code == 200 || code == 206)
                        offset, length, total = range
                        expected_range = "bytes #{offset}-#{offset + length - 1}/#{total}"
                        encoding = res["content-encoding"].to_s.strip.downcase
                        unless code == 206 && res["content-range"] == expected_range &&
                               [nil, length].include?(expected_length(uri, res)) && ["", "identity"].include?(encoding)
                            raise NetworkError.new("#{uri}: invalid HTTP #{code} Range response", url: uri.to_s, status: code)
                        end
                        return [:ok, yield(res)]
                    elsif code == 200
                        expected = expected_length(uri, res)
                        result = yield(res)
                        check_length!(uri, expected, result.size)
                        return [:ok, result]
                    end
                    res.read_body { |_| } if code != 304
                    return [:redirect, res["location"]] if REDIRECTS.include?(code)
                    return [:status, code, code == 429 || code >= 500 ? retry_after(res["retry-after"]) : nil]
                end
            end
        end

        # The Content-Length of the body as it is read, or nil: there is none,
        # or Net::HTTP decodes a content-encoded body. Content-Length values
        # that differ, or are not numbers, are a bad response (network).
        def expected_length(uri, res)
            values = Array(res.get_fields("content-length")).flat_map { |v| v.split(",") }.map(&:strip)
            return nil if values.empty?
            nums = values.map { |v| Integer(v, 10, exception: false) }
            if nums.include?(nil) || nums.uniq.size > 1
                raise Net::HTTPBadResponse, "#{uri}: Content-Length #{values.join(', ')}"
            end
            enc = res["content-encoding"].to_s.strip.downcase
            return nil if res.decode_content && !(enc.empty? || enc == "identity")
            nums.first
        end

        # Net::HTTP accepts a body that ends before its Content-Length; the
        # SDK treats it as a network error (README suite choices).
        def check_length!(uri, expected, got)
            return if expected.nil? || got == expected
            raise EOFError, "#{uri}: body ended after #{got} of #{expected} bytes"
        end

        # An HTTP date as a Time, or nil. Impossible calendar fields, hour 24,
        # a leap second and the wrong weekday are malformed:
        # Time.httpdate would roll them over into another date.
        def http_date(v)
            f = Date._httpdate(v)
            return nil unless f && f[:year] && f[:mon] && f[:mday] && f[:hour] && f[:min] && f[:sec]
            return nil unless Date.valid_date?(f[:year], f[:mon], f[:mday], Date::GREGORIAN)
            return nil unless f[:hour] <= 23 && f[:min] <= 59 && f[:sec] <= 59
            return nil if f[:wday] && f[:wday] != Date.new(f[:year], f[:mon], f[:mday], Date::GREGORIAN).wday
            Time.httpdate(v)
        rescue ArgumentError
            nil
        end

        # Retry-After in seconds (a number, or an HTTP date), at most 60; nil
        # when it is missing or malformed.
        def retry_after(value)
            return nil if value.nil?
            v = value.strip
            s = Integer(v, 10, exception: false)
            if s.nil?
                t = http_date(v)
                return nil if t.nil?
                s = [(t - Time.now).ceil, 0].max
            end
            s >= 0 ? [s, MAX_RETRY_AFTER].min : nil
        end

        def unescape(part)
            part && URI::DEFAULT_PARSER.unescape(part)
        end

        def connection(uri)
            http = if @proxy
                       # The URL's user and password are percent-encoded; the proxy wants them decoded.
                       Net::HTTP.new(uri.host, uri.port, @proxy.host, @proxy.port, unescape(@proxy.user), unescape(@proxy.password))
                   else
                       Net::HTTP.new(uri.host, uri.port) # :ENV proxy: http(s)_proxy and no_proxy
                   end
            http.open_timeout = @open_timeout
            http.read_timeout = @read_timeout
            http.write_timeout = @read_timeout if http.respond_to?(:write_timeout=)
            if uri.scheme == "https"
                http.use_ssl = true
                http.verify_mode = OpenSSL::SSL::VERIFY_PEER
                http.ca_file = @ca_file if @ca_file
            end
            http
        end
    end
end
