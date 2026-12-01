# Station records read over the network come in batches (ruby -Iruby/lib
# ruby/test/test_batch_records.rb). A discovery query tells the BGZF source
# the records it reads, and a network read brings the uncached ones in
# multi-range requests. Each record is still checked and cached alone, and a
# server that does not send multipart/byteranges gets one Range request per
# span, a few at once.
require_relative "support"
require "zlib"

class BatchedRecordsTest < Minitest::Test
    include TestSupport

    D = "20991231.2".freeze
    ARCHIVE = "OTC_#{D}.jsonl.gz".freeze

    # The archive's answers. mode: :multipart (multipart/byteranges), :ignore
    # (a multi-range request gets 200 and the whole file), :corrupt_one (the
    # last part's last byte flipped) or :corrupt_all (every part flipped).
    # A single Range is always answered correctly. One thread per
    # connection, so overlapping requests are observable.
    class ArchiveServer
        attr_reader :ranges, :peak

        def initialize(assets, mode)
            @assets = assets
            @mode = mode
            @ranges = []
            @active = 0
            @peak = 0
            @lock = Mutex.new
            @tcp = TCPServer.new("127.0.0.1", 0)
            @thread = Thread.new do
                loop do
                    sock = @tcp.accept
                    Thread.new(sock) { |s| handle(s) }
                rescue IOError, SystemCallError
                    break
                end
            end
        end

        def url
            "http://127.0.0.1:#{@tcp.addr[1]}/"
        end

        def stop
            @tcp.close
            @thread.join
        end

        private

        def handle(sock)
            path = sock.gets.to_s.split(" ")[1].to_s
            headers = {}
            while (line = sock.gets) && line != "\r\n"
                name, value = line.split(":", 2)
                headers[name.strip.downcase] = value.to_s.strip
            end
            status, out, body = answer(path.delete_prefix("/"), headers["range"])
            head = +"HTTP/1.1 #{status} X\r\nConnection: close\r\nContent-Length: #{body.bytesize}\r\n"
            out.each { |k, v| head << "#{k}: #{v}\r\n" }
            sock.write(head + "\r\n")
            sock.write(body)
        rescue IOError, SystemCallError
            nil
        ensure
            sock.close
        end

        def answer(name, range)
            return [200, {}, @assets.fetch(name)] unless name == ARCHIVE
            @lock.synchronize do
                @ranges << range
                @active += 1
                @peak = [@peak, @active].max
            end
            begin
                archive_answer(@assets.fetch(name), range)
            ensure
                @lock.synchronize { @active -= 1 }
            end
        end

        def archive_answer(archive, range)
            return [200, {}, archive] unless range
            spans = range.delete_prefix("bytes=").split(",").map { |s| s.split("-").map(&:to_i) }
            if spans.size == 1
                start, finish = spans[0]
                sleep 0.05 if @mode == :ignore # the requests overlap, so the bound on them is observable
                return [206, { "Content-Range" => "bytes #{start}-#{finish}/#{archive.bytesize}" }, archive.byteslice(start..finish)]
            end
            return [200, {}, archive] if @mode == :ignore
            body = +"".b
            spans.each_with_index do |(start, finish), i|
                data = archive.byteslice(start..finish).dup
                data.setbyte(data.bytesize - 1, data.getbyte(data.bytesize - 1) ^ 0xFF) if @mode == :corrupt_all || (@mode == :corrupt_one && i == spans.size - 1)
                body << "\r\n--b\r\nContent-Type: application/gzip\r\nContent-Range: bytes #{start}-#{finish}/#{archive.bytesize}\r\n\r\n".b << data
            end
            body << "\r\n--b--\r\n".b
            [206, { "Content-Type" => "multipart/byteranges; boundary=b" }, body]
        end
    end

    def member(value)
        deflater = Zlib::Deflate.new(Zlib::DEFAULT_COMPRESSION, -Zlib::MAX_WBITS)
        compressed = deflater.deflate(value, Zlib::FINISH)
        deflater.close
        size = 18 + compressed.bytesize + 8
        [31, 139, 8, 4, 0, 0, 0, 0, 0, 255, 6, 0, 66, 67, 2, 0].pack("C*") +
            [size - 1].pack("v") + compressed + [Zlib.crc32(value), value.bytesize].pack("V2")
    end

    # The good fixture's active stations as a BGZF release with one member
    # per JSONL line, and a pointer to it: {name => bytes}.
    def assets
        doc = JSON.parse(File.read(File.join(FIXTURES, "good/OTC_#{D}.json")))
        stations = doc.fetch("stations").select { |station| station.fetch("status", "active") == "active" }
        records = stations.map { |station| JSON.generate(station) }
        members = records.map { |record| member(record + "\n") }
        entries = []
        rows = []
        logical = physical = 0
        stations.each_with_index do |station, i|
            entries << OpenTideConstants::Reader.index_entry(station, logical, records[i].bytesize)
            rows << { "station_id" => station.fetch("station_id"), "offset" => logical, "length" => records[i].bytesize,
                      "sha256" => Digest::SHA256.hexdigest(records[i]), "bgzf_virtual_offset" => (physical * 65_536).to_s,
                      "compressed_offset" => physical, "compressed_length" => members[i].bytesize, "block_count" => 1 }
            logical += records[i].bytesize + 1
            physical += members[i].bytesize
        end
        entries.each do |entry|
            next if entry["kind"] || !entry["reference_station_id"]
            entry["kind"] = entries.find { |reference| reference["station_id"] == entry["reference_station_id"] }.fetch("kind")
        end
        boundaries = rows.drop(1).flat_map { |row| [row.fetch("compressed_offset"), row.fetch("offset")] }
        out = { ARCHIVE => members.join, "#{ARCHIVE}.gzi" => [rows.length - 1, *boundaries].pack("Q<*"),
                "OTC_#{D}.meta.json" => JSON.generate(doc.reject { |key, _| key == "stations" }) }
        identity = { "index_version" => 1, "datestamp" => D, "jsonl" => "OTC_#{D}.jsonl",
                     "jsonl_sha256" => Digest::SHA256.hexdigest(records.join("\n") + "\n"), "jsonl_size" => logical }
        index = JSON.generate(identity.merge("stations" => entries))
        out["OTC_#{D}.index-v1.json.gz"] = Zlib.gzip(index)
        directory = identity.merge("stations" => rows,
                                   "bgzf" => { "filename" => ARCHIVE, "bytes" => physical, "sha256" => Digest::SHA256.hexdigest(out[ARCHIVE]),
                                               "gzi_filename" => "#{ARCHIVE}.gzi", "gzi_sha256" => Digest::SHA256.hexdigest(out["#{ARCHIVE}.gzi"]) },
                                   "provenance" => { "metadata_sha256" => Digest::SHA256.hexdigest(out["OTC_#{D}.meta.json"]),
                                                     "existing_index_sha256" => Digest::SHA256.hexdigest(index) })
        out["OTC_#{D}.station-index.json.gz"] = Zlib.gzip(JSON.generate(directory))
        out["OTC_#{D}.sha256"] = out.sort.map { |name, bytes| "#{Digest::SHA256.hexdigest(bytes)}  #{name}\n" }.join
        pointer = { "datestamp" => D, "format_version" => doc["format_version"], "min_reader_version" => doc.dig("release", "min_reader_version"),
                    "files" => out.sort.map { |name, bytes| { "name" => name, "url" => name, "sha256" => Digest::SHA256.hexdigest(bytes), "size" => bytes.bytesize } } }
        out["OTC_latest-f1.json"] = JSON.generate(pointer)
        @active = stations.size
        @rows = rows
        out
    end

    def setup
        @assets = assets
        # one range per member: without this the fixture's adjacent members are read as one range
        @gap = codec::MERGE_GAP if codec.const_defined?(:MERGE_GAP, false)
        codec.send(:remove_const, :MERGE_GAP) if codec.const_defined?(:MERGE_GAP, false)
        codec.const_set(:MERGE_GAP, -1)
        OpenTideConstants.open(file: release_file("jsonl") { |_| nil }) do |local|
            @expected = local.bbox(south: -90, west: -180, north: 90, east: 180).map { |s| JSON.generate(s.raw) }
        end
    end

    def teardown
        @server&.stop
        codec.send(:remove_const, :MERGE_GAP)
        codec.const_set(:MERGE_GAP, @gap) if @gap
    ensure
        super
    end

    def codec
        OpenTideConstants.const_get(:BGZF, false)
    end

    def serve_archive(mode)
        @server = ArchiveServer.new(@assets, mode)
    end

    # The cached station records: each file's name is the SHA-256 of its bytes.
    def records(cache)
        Dir[File.join(cache, "v1/releases/#{D}/station-records/*.json")].map do |path|
            assert_equal File.basename(path, ".json"), Digest::SHA256.file(path).hexdigest, path
            File.basename(path, ".json")
        end
    end

    def query(cache)
        OpenTideConstants.open(base_url: @server.url, cache_dir: cache) do |client|
            client.bbox(south: -90, west: -180, north: 90, east: 180).map { |s| JSON.generate(s.raw) }
        end
    end

    def test_discovery_reads_its_records_in_one_multi_range_request
        serve_archive(:multipart)
        cache = tmpdir
        assert_equal @expected, query(cache)
        assert_equal 1, @server.ranges.size, @server.ranges.inspect
        assert_equal @active - 1, @server.ranges[0].count(",")
        assert_equal @active, records(cache).size
    end

    def test_server_that_ignores_multi_range_gets_bounded_single_ranges
        serve_archive(:ignore)
        cache = tmpdir
        assert_equal @expected, query(cache)
        multi = @server.ranges.select { |r| r.include?(",") }
        assert_equal 1, multi.size, @server.ranges.inspect
        single = @server.ranges.reject { |r| r.include?(",") }
        assert_equal multi[0].delete_prefix("bytes=").split(",").map { |s| "bytes=#{s}" }.sort, single.sort
        assert_operator @server.peak, :>, 1
        assert_operator @server.peak, :<=, 8
        assert_equal @active, records(cache).size
    end

    def test_a_corrupt_part_is_not_cached_and_is_read_again
        serve_archive(:corrupt_one)
        cache = tmpdir
        assert_equal @expected, query(cache)
        assert_equal 1, @server.ranges.count { |r| r.include?(",") }, @server.ranges.inspect
        # the corrupt record came again in a Range of its own, and only its checked bytes are cached
        assert_equal 1, @server.ranges.count { |r| !r.include?(",") }, @server.ranges.inspect
        assert_equal @active, records(cache).size
    end

    def test_a_corrupt_record_that_the_query_needs_is_a_checksum_error
        serve_archive(:corrupt_all)
        cache = tmpdir
        assert_raises(OpenTideConstants::ChecksumError) { query(cache) }
        assert(@server.ranges.any? { |r| r.include?(",") }, @server.ranges.inspect)
        assert_empty records(cache)
    end

    # The station ids of one archive request's ranges.
    def ids(request)
        by_start = @rows.to_h { |row| [row["compressed_offset"], row["station_id"]] }
        request.delete_prefix("bytes=").split(",").map { |span| by_start.fetch(span.split("-")[0].to_i) }
    end

    def test_a_reference_station_comes_with_its_subordinate
        serve_archive(:multipart)
        hits = OpenTideConstants.open(base_url: @server.url, cache_dir: tmpdir) { |c| c.near(lat: 37.772, lon: -122.3, radius_km: 1) }
        assert_equal ["OTC-T-0003"], hits.map { |h| h.station.station_id }
        # OTC-T-0003 is a subordinate of OTC-T-0001, 15 km away, whose record its station reads
        assert_equal [%w[OTC-T-0001 OTC-T-0003]], @server.ranges.map { |r| ids(r) }
    end

    def test_a_batch_holds_only_what_the_query_can_use
        serve_archive(:multipart)
        OpenTideConstants.open(base_url: @server.url, cache_dir: tmpdir) do |client|
            assert_equal "OTC-T-0020", client.nearest(lat: 21.3, lon: -157.9).station.station_id
            assert_equal [["OTC-T-0020"]], @server.ranges.map { |r| ids(r) }
            @server.ranges.clear
            norway = client.bbox(south: -90, west: -180, north: 90, east: 180, country: "NOR")
            assert_equal %w[OTC-T-0006 OTC-T-0011], norway.map(&:station_id)
            assert_equal [%w[OTC-T-0006 OTC-T-0011]], @server.ranges.map { |r| ids(r) }
        end
    end

    def test_each_thread_has_its_own_hint
        serve_archive(:multipart)
        OpenTideConstants.open(base_url: @server.url, cache_dir: tmpdir) do |client|
            source = client.release.instance_variable_get(:@io)
            source.hint(@rows.map { |row| row["offset"] })
            begin
                assert_equal [], Thread.new { source.send(:following, @rows[0]) }.value
                assert_equal @rows.size - 1, source.send(:following, @rows[0]).size
            ensure
                source.hint([])
            end
        end
    end

    DATA = ((0..255).to_a.pack("C*") * 400).freeze
    # three spans with 40 000 bytes between them: a part that brings those bytes is far over the size cap
    SPANS = [[100, 50], [40_000, 60], [80_000, 70]].freeze

    # Reads spans from a file served for Range requests. mode: :shuffled (the
    # parts in reverse order), :omit (the last part left out), :extra (a part
    # that was not asked for first), :oversized (one part from the first
    # start to the last end), :refuse (416), :merged (one 206 part, not
    # multipart, that covers every span). A single Range is always answered
    # correctly. Returns the Range header of each request.
    def read_spans(mode, spans = SPANS)
        total = DATA.bytesize
        ranges = []
        server = TestSupport::Server.new do |_path, headers|
            ranges << headers["range"]
            asked = headers["range"].delete_prefix("bytes=").split(",").map { |x| x.split("-").map(&:to_i) }
            next [206, { "Content-Range" => "bytes #{asked[0][0]}-#{asked[0][1]}/#{total}" }, DATA.byteslice(asked[0][0]..asked[0][1])] if asked.size == 1
            next [416, { "Content-Range" => "bytes */#{total}" }, ""] if mode == :refuse
            if mode == :merged
                a, b = asked[0][0], asked[-1][1]
                next [206, { "Content-Range" => "bytes #{a}-#{b}/#{total}" }, DATA.byteslice(a..b)]
            end
            parts = case mode
                    when :oversized then [[asked[0][0], asked[-1][1]]]
                    when :shuffled then asked.reverse
                    when :omit then asked[0...-1]
                    when :extra then [[total - 10, total - 1]] + asked
                    end
            body = parts.map { |a, b| "\r\n--b\r\nContent-Range: bytes #{a}-#{b}/#{total}\r\n\r\n".b + DATA.byteslice(a..b) }.join + "\r\n--b--\r\n"
            [206, { "Content-Type" => "multipart/byteranges; boundary=b" }, body]
        end
        (@servers ||= []) << server
        got = OpenTideConstants::HTTP.new.get_ranges(server.url("/f"), spans, total)
        assert_equal spans.to_h { |a, n| [a, DATA.byteslice(a, n)] }, got
        ranges
    end

    def test_parts_out_of_order
        assert_equal 1, read_spans(:shuffled).size
    end

    def test_a_part_left_out_is_read_alone
        assert_equal ["bytes=80000-80069"], read_spans(:omit).drop(1)
    end

    def test_a_part_not_asked_for_is_ignored
        assert_equal 1, read_spans(:extra).size
    end

    def test_an_oversized_answer_falls_back_to_single_ranges
        assert_equal %w[bytes=100-149 bytes=40000-40059 bytes=80000-80069], read_spans(:oversized).drop(1).sort
    end

    def test_a_refused_multi_range_falls_back_to_single_ranges
        assert_equal 4, read_spans(:refuse).size
    end

    def test_one_part_that_covers_every_span
        assert_equal 1, read_spans(:merged, [[100, 50], [200, 60], [300, 70]]).size
    end

    def test_multipart_parts_and_bad_bodies
        http = OpenTideConstants::HTTP
        body = "\r\n--b\r\nContent-Range: bytes 0-2/10\r\n\r\nabc\r\n--b\r\ncontent-range: bytes 5-6/10\r\n\r\nxy\r\n--b--\r\n".b
        assert_equal [[0, "abc"], [5, "xy"]], http.multipart_byteranges(body, "multipart/byteranges; boundary=b", 10)
        assert_equal [[0, "abc"], [5, "xy"]], http.multipart_byteranges(body, 'multipart/byteranges; boundary="b"', 10)
        [[body, 11], [body.sub("abc", "ab"), 10], [body[0...-8], 10], [body.sub("0-2", "2-0"), 10]].each do |bad, total|
            assert_raises(ArgumentError) { http.multipart_byteranges(bad, "multipart/byteranges; boundary=b", total) }
        end
        assert_raises(ArgumentError) { http.multipart_byteranges(body, "multipart/byteranges", 10) }
    end
end
