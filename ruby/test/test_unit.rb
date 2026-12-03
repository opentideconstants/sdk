# Unit tests (ruby -Iruby/lib ruby/test/test_unit.rb). These tests exercise the public SDK.
$LOAD_PATH.unshift(File.expand_path("../lib", __dir__))
require "minitest/autorun"
require "json"
require "tmpdir"
require "fileutils"
require "zlib"
require "digest"
require "opentideconstants"
require "weakref"

ROOT = File.expand_path("../..", __dir__)
FIXTURES = File.join(ROOT, "tests", "fixtures")

class HistoricalFingerprintEncodingTest < Minitest::Test
    def test_shared_typed_binary_vectors
        encode = OpenTideConstants.const_get(:HistoricalFingerprint, false).method(:encode)
        assert_equal "4f000000025300000001784e3ff000000000000053000000017941000000025a46",
                     encode.call({ "y" => [nil, false], "x" => 1 }).unpack1("H*")
        assert_equal encode.call(-0.0), encode.call(0)
        assert_equal encode.call(1.0), encode.call(1)
        refute_equal encode.call(true), encode.call(1)
        refute_equal encode.call("\u00e9"), encode.call("e\u0301")
    end
end

class FoldTest < Minitest::Test
    def test_letters_that_do_not_decompose
        assert_equal %w[tromso alesund leba strasse],
                     %w[Tromsø Ålesund Łeba Straße].map { |x| OpenTideConstants::Fold.fold(x) }
    end

    def test_packaged_table_is_the_suite_table
        pkg = File.join(ROOT, "ruby", "lib", "opentideconstants", "name_fold.json")
        assert_equal File.binread(File.join(ROOT, "conformance", "name_fold.json")), File.binread(pkg)
    end
end

class VersionTest < Minitest::Test
    R = OpenTideConstants::Release

    def test_supported_format
        assert_equal [1], OpenTideConstants::SUPPORTED_FORMAT_MAJORS
        assert_equal "1.0", OpenTideConstants::SUPPORTED_FORMAT_VERSION
        sf = JSON.parse(File.read(File.join(ROOT, "ruby", "supported-formats.json")))
        assert_equal OpenTideConstants::SUPPORTED_FORMAT_VERSION, sf["supported_format_version"]
        assert_equal OpenTideConstants::VERSION, sf["version"]
        assert_equal "ruby", sf["language"]
    end

    def test_readable_versions
        assert R.readable_version?("1.0")
        refute R.readable_version?("1.1")
        refute R.readable_version?("1.99")
        refute R.readable_version?("2.0")
        assert R.supported_major?("1.7")
        refute R.supported_major?("0.5")
        refute R.supported_major?("2.0")
        assert_nil R.version_key("1")
    end

    def test_counter_order
        ds = %w[20991231.10 20991231 20991231.2 20991230]
        assert_equal %w[20991230 20991231 20991231.2 20991231.10], ds.sort_by { |d| OpenTideConstants::Cache.datestamp_key(d) }
    end
end

class BGZFBoundedSourceTest < Minitest::Test
    def member(value)
        deflater = Zlib::Deflate.new(Zlib::DEFAULT_COMPRESSION, -Zlib::MAX_WBITS)
        compressed = deflater.deflate(value, Zlib::FINISH)
        deflater.close
        size = 18 + compressed.bytesize + 8
        [31, 139, 8, 4, 0, 0, 0, 0, 0, 255, 6, 0, 66, 67, 2, 0].pack("C*") +
            [size - 1].pack("v") + compressed + [Zlib.crc32(value), value.bytesize].pack("V2")
    end

    def codec
        OpenTideConstants.const_get(:BGZF, false)
    end

    # Real BGZF records with the legacy discovery projection, not mocked I/O.
    def with_bgzf_policy(doc, omit: %w[source_record_id source_version datum], omit_entry: [])
        stations = doc.fetch("stations").select { |station| station.fetch("status", "active") == "active" }
        records = stations.map { |station| JSON.generate(station) }
        members = records.map { |record| member(record + "\n") }
        entries = []
        rows = []
        logical = physical = 0
        stations.each_with_index do |station, i|
            entry = OpenTideConstants::Reader.index_entry(station, logical, records[i].bytesize)
            entry["sets"].each { |cs| omit.each { |key| cs.delete(key) } }
            omit_entry.each { |key| entry.delete(key) }
            entries << entry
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
        Dir.mktmpdir("otc-bgzf-policy") do |directory|
            prefix = File.join(directory, "OTC_20991231.2")
            File.binwrite(prefix + ".jsonl.gz", members.join)
            boundaries = rows.drop(1).flat_map { |row| [row.fetch("compressed_offset"), row.fetch("offset")] }
            File.binwrite(prefix + ".jsonl.gz.gzi", [rows.length - 1, *boundaries].pack("Q<*"))
            File.write(prefix + ".meta.json", JSON.generate(doc.reject { |key, _| key == "stations" }))
            identity = { "index_version" => 1, "datestamp" => "20991231.2", "jsonl" => "OTC_20991231.2.jsonl",
                         "jsonl_sha256" => Digest::SHA256.hexdigest(records.join("\n") + "\n"), "jsonl_size" => logical }
            index = JSON.generate(identity.merge("stations" => entries))
            Zlib::GzipWriter.open(prefix + ".index-v1.json.gz") { |gzip| gzip.write(index) }
            metadata = identity.merge("stations" => rows,
                                      "bgzf" => { "filename" => File.basename(prefix + ".jsonl.gz"), "bytes" => physical,
                                                  "sha256" => Digest::SHA256.file(prefix + ".jsonl.gz").hexdigest,
                                                  "gzi_filename" => File.basename(prefix + ".jsonl.gz.gzi"),
                                                  "gzi_sha256" => Digest::SHA256.file(prefix + ".jsonl.gz.gzi").hexdigest },
                                      "provenance" => { "metadata_sha256" => Digest::SHA256.file(prefix + ".meta.json").hexdigest,
                                                        "existing_index_sha256" => Digest::SHA256.hexdigest(index) })
            Zlib::GzipWriter.open(prefix + ".station-index.json.gz") { |gzip| gzip.write(JSON.generate(metadata)) }
            files = codec.names("20991231.2").map { |name| File.join(directory, name) }
            File.write(prefix + ".sha256", files.map { |path| "#{Digest::SHA256.file(path).hexdigest}  #{File.basename(path)}\n" }.join)
            yield prefix + ".jsonl.gz"
        end
    end

    def observe_bgzf_reads
        reads = []
        trace = TracePoint.new(:return) do |event|
            if event.defined_class == codec::Source && event.method_id == :acquire_record
                reads << event.binding.local_variable_get(:row).fetch("station_id")
            end
        end
        trace.enable { yield reads }
    end

    def test_bgzf_ordinary_first_yield_uses_represented_policy_metadata
        doc = JSON.parse(File.read(File.join(FIXTURES, "good/OTC_20991231.2.json")))
        with_bgzf_policy(doc) do |path|
            OpenTideConstants.open(file: path) do |client|
                observe_bgzf_reads do |reads|
                    first = client.iter_stations.first
                    assert_equal "OTC-T-0001", first.station_id
                    assert_equal [first.station_id], reads, "first yield read unrelated station payloads"
                end
            end
        end
    end

    def test_bgzf_ordinary_policy_rejects_ineligible_rows_without_private_body_reads
        doc = JSON.parse(File.read(File.join(FIXTURES, "good/OTC_20991231.2.json")))
        doc.fetch("stations").first.fetch("constant_sets").each { |cs| cs["qc_status"] = "flagged" }
        with_bgzf_policy(doc) do |path|
            OpenTideConstants.open(file: path) do |client|
                transient = []
                trace = TracePoint.new(:return) do |event|
                    next unless event.defined_class == OpenTideConstants::Release && event.method_id == :parse_station
                    raw = event.return_value.first
                    next unless raw.is_a?(Hash) && %w[OTC-T-0001 OTC-T-0002 OTC-T-0003].include?(raw["station_id"])
                    transient << WeakRef.new(raw)
                    Array(raw["constant_sets"]).each { |cs| transient << WeakRef.new(cs["constituents"]) if cs["constituents"] }
                end
                observe_bgzf_reads do |reads|
                    first = trace.enable { client.iter_stations.first }
                    assert_equal "OTC-T-0004", first.station_id
                    # An omitted alternatives field is unknown in a legacy index.
                    # Each rejected row must be checked once before moving on.
                    assert_equal %w[OTC-T-0001 OTC-T-0002 OTC-T-0003 OTC-T-0004], reads
                    assert_equal [first.station_id], client.release.instance_variable_get(:@station_cache).keys,
                                 "legacy policy hydration retained rejected Stations"
                    summaries = client.release.instance_variable_get(:@state).fetch(:policy_entries)
                    summaries.each_value do |entry|
                        assert_nil entry.station
                        assert entry.sets.none? { |cs| cs.key?("constituents") }, "policy summary retained constituent arrays"
                        assert_nil entry.prediction_profiles, "discovery hydrated unused profile bindings"
                    end
                    GC.start
                    assert transient.none?(&:weakref_alive?), "legacy hydration retained complete rejected station bodies"
                    reads.clear
                    assert_equal first.station_id, client.iter_stations.first.station_id
                    assert_empty reads, "legacy policy rows were read again"
                    reads.clear
                    assert_empty client.stations(country: "ZZ")
                    assert_empty client.stations(type: "removed")
                    assert_empty client.stations(kind: "future-kind")
                    assert_empty reads, "cheap scalar rejection read station bodies"
                end
            end
        end
    end

    def test_bgzf_legacy_missing_alternative_requires_read_but_complete_metadata_does_not
        doc = JSON.parse(File.read(File.join(FIXTURES, "good/OTC_20991231.2.json")))
        first = doc.fetch("stations").first
        first.fetch("constant_sets").each { |cs| cs["qc_status"] = "flagged" }
        first["subordinate_offset_alternatives"] = [{
            "offset_id" => first["station_id"] + "/retained",
            "offsets" => { "reference_station_id" => "OTC-T-0004", "height_adjusted_type" => "A",
                           "source" => "retained-value", "source_type" => "gauge", "time_offset_high_min" => 1.5,
                           "time_offset_low_min" => 2.5, "height_offset_high" => 0.1, "height_offset_low" => 0.2 }
        }]
        [[], ["subordinate_offset_alternatives"]].each do |omitted|
            with_bgzf_policy(doc, omit_entry: omitted) do |path|
                OpenTideConstants.open(file: path) do |client|
                    observe_bgzf_reads do |reads|
                        entries = client.release.__send__(:filter, { source: "retained-value", source_type: "gauge" }, lazy: true)
                        assert_equal "OTC-T-0001", entries.first.station_id, "legacy hydration lost the eligible reference-row alternative"
                        assert_equal(omitted.empty? ? [] : ["OTC-T-0001"], reads,
                                     "reference-only lookup demanded its own alternatives or unused profile bindings")
                        reads.clear
                        client.release.instance_variable_get(:@station_cache).clear
                        assert_equal "OTC-T-0001", client.release.__send__(:filter, { source: "retained-value" }, lazy: true).first.station_id
                        assert_empty reads, "validated compact legacy summary was not reused"
                        assert_empty client.release.instance_variable_get(:@station_cache), "policy-only selection retained a complete Station"
                    end
                end
            end
        end
    end

    # The discovery index leaves out subordinate_offset_alternatives, so a
    # station's eligibility reads its record. near, bbox, nearest and search
    # test the index geometry and names first: a query must read the records
    # of the stations it can return, not every record of the release.
    def test_bgzf_discovery_reads_only_the_records_it_returns
        doc = JSON.parse(File.read(File.join(FIXTURES, "good/OTC_20991231.2.json")))
        with_bgzf_policy(doc, omit_entry: ["subordinate_offset_alternatives"]) do |path|
            OpenTideConstants.open(file: path) do |client|
                assert_operator client.release.station_count, :>, 10
                queries = [
                    [-> { client.near(lat: 37.8063, lon: -122.4659, radius_km: 1).map { |h| h.station.station_id } }, ["OTC-T-0001"]],
                    [-> { client.bbox(south: 69, west: 18, north: 70, east: 19).map(&:station_id) }, ["OTC-T-0006"]],
                    [-> { [client.nearest(lat: 21.3, lon: -157.9).station.station_id] }, ["OTC-T-0020"]],
                    [-> { client.search(name: "alameda").map(&:station_id) }, ["OTC-T-0003"]],
                    [-> { client.near(lat: 37.8063, lon: -122.4659, radius_km: 50, limit: 1).map { |h| h.station.station_id } }, ["OTC-T-0001"]]
                ]
                queries.each_with_index do |(query, expected), number|
                    observe_bgzf_reads do |reads|
                        assert_equal expected, query.call, "query #{number}"
                        assert_empty reads - expected, "query #{number} read records it does not return"
                    end
                end
            end
        end
    end

    def test_bgzf_legacy_policy_preserves_flags_sources_bins_and_commercial_filters
        doc = JSON.parse(File.read(File.join(FIXTURES, "good/OTC_20991231.2.json")))
        filters = [{}, { include_flagged: true }, { include_fallback: true }, { source: "noaa" },
                   { source_type: "gauge" }, { kind: :current }, { country: "USA", type: :subordinate }]
        [false, true].each do |commercial|
            expected = OpenTideConstants::Reader.eager_from_doc(doc, files: [], checks: {}, commercial_only: commercial)
            with_bgzf_policy(doc) do |path|
                OpenTideConstants.open(file: path, commercial_only: commercial) do |client|
                    filters.each do |filter|
                        ids = expected.stations(**filter).map(&:station_id)
                        assert_equal ids, client.iter_stations(**filter).map(&:station_id), filter.inspect
                    end
                end
            end
            expected.__send__(:close)
        end
    end

    def test_bgzf_legacy_strict_attribution_uses_effective_recommendation
        doc = JSON.parse(File.read(File.join(ROOT, 'conformance/fixtures/predict/OTC_20991231.7.json')))
        doc.fetch('release')['datestamp'] = '20991231.2'
        doc['stations'].select! { |station| %w[OTC-P-0001 OTC-P-0035].include?(station.fetch('station_id')) }
        station = doc.fetch('stations').find { |item| item['station_id'] == 'OTC-P-0001' }
        station.fetch('constant_sets').find { |set| set['set_id'] == 'OTC-P-0001/noaa' }['fallback'] = { 'reason' => 'licence_reading', 'basis' => 'Synthetic policy control' }
        with_bgzf_policy(doc, omit: %w[fallback source_record_id source_version datum]) do |path|
            OpenTideConstants.open(file: path, commercial_only: true, commercial_basis: :strict) do |client|
                selected = client.require_station('OTC-P-0001')
                assert_equal 'OTC-P-0001/noaa', selected.recommended_set.set_id
                assert_predicate selected.constant_set('OTC-P-0001/noaa'), :recommended?
                refute_predicate selected.constant_set('OTC-P-0001/gesla-fit'), :recommended?
                sets = selected.constant_sets(include_no_constants: true)
                assert_equal 'OTC-P-0001/noaa', sets.first.set_id
                rebuilt = OpenTideConstants::Station.new(selected.raw, sets: sets.to_a, kind: selected.kind, validation: selected.validation)
                assert_same selected.recommended_set, rebuilt.recommended_set
                assert_instance_of Array, sets
                credit = client.attribution([selected])
                assert_includes credit, 'Example Gauge Agency'
                refute_includes credit, 'Example Ocean Service'
            end
        end
    end

    def test_bgzf_query_closed_midway_clears_its_thread_hint
        doc = JSON.parse(File.read(File.join(FIXTURES, "good/OTC_20991231.2.json")))
        with_bgzf_policy(doc, omit: %w[source_record_id source_version datum fallback current_bins]) do |path|
            OpenTideConstants.open(file: path) do |client|
                source = client.instance_variable_get(:@release).instance_variable_get(:@io)
                key = source.instance_variable_get(:@hint_key)
                hinted = false
                # The release's source closes (as another thread's close does) while the query reads a record under its hint.
                source.define_singleton_method(:acquire_record) do |row|
                    unless hinted
                        hinted = !Thread.current[key].nil?
                        close if hinted
                    end
                    super(row)
                end
                begin
                    client.bbox(south: -90, west: -180, north: 90, east: 180)
                rescue OpenTideConstants::Error
                    nil
                end
                assert hinted, "the query read a record under its hint"
                assert source.closed?
                assert_nil Thread.current[key], "a release closed during a query left its hint on the thread"
            end
        end
    end

    def test_bgzf_hydrated_policy_summary_survives_station_cache_eviction
        doc = JSON.parse(File.read(File.join(FIXTURES, "good/OTC_20991231.2.json")))
        with_bgzf_policy(doc, omit: %w[source_record_id source_version datum fallback current_bins]) do |path|
            OpenTideConstants.open(file: path) do |client|
                observe_bgzf_reads do |reads|
                    refute_empty client.release.stations
                    assert_operator reads.length, :>, 0
                    # Emulate normal Station LRU eviction without creating 257 large fits.
                    client.release.instance_variable_get(:@station_cache).clear
                    reads.clear
                    stations = client.release.stations
                    refute_empty stations
                    # Each evicted Station is read again once, to materialize it; its policy needs no second read.
                    assert_equal stations.map(&:station_id).sort, reads.sort, "a checked policy summary was discarded with the Station"
                end
            end
        end
    end

    def historical_policy_document
        JSON.parse(File.read(File.join(FIXTURES, "good/OTC_20991231.2.json")))
    end

    def test_bgzf_historical_policy_demands_private_reference_metadata
        # Synthetic markers cannot stand in for authenticated historical profiles.
        # The source-bound positive path is checked with private release replay.
        ordinary = historical_policy_document
        with_bgzf_policy(ordinary) do |path|
            OpenTideConstants.open(file: path) do |client|
                assert_equal "OTC-T-0003", client.require_station("OTC-T-0003").station_id
            end
        end
        markers = {
            "offset identity" => ->(off) { off["offset_id"] = "synthetic-untrusted-offset" },
            "fallback reason" => ->(off) { off["fallback"] = { "reason" => "historical_offsets" } },
            "quality flag" => ->(off) { off["qc_flags"] = [{ "flag" => "fallback:historical_offsets" }] }
        }
        markers.each do |label, mark|
            doc = historical_policy_document
            station = doc.fetch("stations").find { |item| item.fetch("station_id") == "OTC-T-0003" }
            mark.call(station.fetch("subordinate_offsets"))
            with_bgzf_policy(doc) do |path|
                [:fallback, :exclude].each do |policy|
                    assert_raises(OpenTideConstants::InvalidReleaseError, label) do
                        OpenTideConstants.open(file: path, historical_offsets_policy: policy) do |client|
                            client.require_station("OTC-T-0003")
                        end
                    end
                end
            end
        end
    end

    def with_bgzf_subordinate(discovery: {})
        doc = JSON.parse(File.read(File.join(FIXTURES, "good/OTC_20991231.2.json")))
        subordinate = doc.fetch("stations").find { |station| station["station_id"] == "OTC-T-0003" }
        reference = doc.fetch("stations").find { |station| station["station_id"] == subordinate.dig("subordinate_offsets", "reference_station_id") }
        records = [reference, subordinate].map { |station| JSON.generate(station) }
        members = records.map { |record| member(record + "\n") }
        entries = []
        rows = []
        logical = physical = 0
        records.each_with_index do |record, i|
            station = [reference, subordinate][i]
            entries << OpenTideConstants::Reader.index_entry(station, logical, record.bytesize)
            rows << { "station_id" => station.fetch("station_id"), "offset" => logical, "length" => record.bytesize,
                      "sha256" => Digest::SHA256.hexdigest(record), "bgzf_virtual_offset" => (physical * 65_536).to_s,
                      "compressed_offset" => physical, "compressed_length" => members[i].bytesize, "block_count" => 1 }
            logical += record.bytesize + 1
            physical += members[i].bytesize
        end
        entries.last["kind"] = entries.first.fetch("kind")
        entries.last.merge!(discovery)
        Dir.mktmpdir("otc-bgzf-subordinate") do |directory|
            prefix = File.join(directory, "OTC_20991231.2")
            File.binwrite(prefix + ".jsonl.gz", members.join)
            File.binwrite(prefix + ".jsonl.gz.gzi", [1, members.first.bytesize, records.first.bytesize + 1].pack("Q<*"))
            File.write(prefix + ".meta.json", JSON.generate(doc.reject { |key, _| key == "stations" }))
            identity = { "index_version" => 1, "datestamp" => "20991231.2", "jsonl" => "OTC_20991231.2.jsonl",
                         "jsonl_sha256" => Digest::SHA256.hexdigest(records.join("\n") + "\n"), "jsonl_size" => logical }
            index = JSON.generate(identity.merge("stations" => entries))
            Zlib::GzipWriter.open(prefix + ".index-v1.json.gz") { |gzip| gzip.write(index) }
            metadata = identity.merge("stations" => rows,
                                      "bgzf" => { "filename" => File.basename(prefix + ".jsonl.gz"), "bytes" => physical,
                                                  "sha256" => Digest::SHA256.file(prefix + ".jsonl.gz").hexdigest,
                                                  "gzi_filename" => File.basename(prefix + ".jsonl.gz.gzi"),
                                                  "gzi_sha256" => Digest::SHA256.file(prefix + ".jsonl.gz.gzi").hexdigest },
                                      "provenance" => { "metadata_sha256" => Digest::SHA256.file(prefix + ".meta.json").hexdigest,
                                                        "existing_index_sha256" => Digest::SHA256.hexdigest(index) })
            Zlib::GzipWriter.open(prefix + ".station-index.json.gz") { |gzip| gzip.write(JSON.generate(metadata)) }
            files = codec.names("20991231.2").map { |name| File.join(directory, name) }
            File.write(prefix + ".sha256", files.map { |path| "#{Digest::SHA256.file(path).hexdigest}  #{File.basename(path)}\n" }.join)
            yield prefix + ".jsonl.gz", subordinate
        end
    end

    def test_bgzf_offset_only_subordinate_resolves_kind_from_its_reference
        with_bgzf_subordinate do |path, raw|
            [:stream, :eager].each do |mode|
                OpenTideConstants.open(file: path, mode: mode) do |client|
                    station = client.require_station(raw.fetch("station_id"))
                    assert_equal :tide, station.kind
                    assert_equal raw, station.raw
                    assert_nil OpenTideConstants::Reader.index_entry(station.raw, 0, 1)["kind"]
                end
            end
        end
    end

    def test_bgzf_offset_only_subordinate_rejects_wrong_derived_kind
        with_bgzf_subordinate(discovery: { "kind" => "current" }) do |path, _raw|
            [:stream, :eager].each do |mode|
                error = assert_raises(OpenTideConstants::InvalidReleaseError) do
                    OpenTideConstants.open(file: path, mode: mode) { |client| client.require_station("OTC-T-0003") }
                end
                assert_match(/wrong derived kind/, error.message)
            end
        end
    end

    def test_bgzf_offset_only_subordinate_rejects_other_source_differences
        with_bgzf_subordinate(discovery: { "name" => "Different", "name_folded" => "different" }) do |path, _raw|
            [:stream, :eager].each do |mode|
                error = assert_raises(OpenTideConstants::InvalidReleaseError) do
                    OpenTideConstants.open(file: path, mode: mode) { |client| client.require_station("OTC-T-0003") }
                end
                assert_match(/BGZF source record differs from discovery index/, error.message)
            end
        end
    end

    def test_bgzf_multiblock_exact_record_and_corrupt_member
        record = "station source" * 20
        first = member("before" + record[0, 70])
        last = member(record[70..] + "\nafter")
        row = { "length" => record.bytesize, "sha256" => Digest::SHA256.hexdigest(record),
                "bgzf_virtual_offset" => "6", "block_count" => 2 }
        assert_equal record, codec.inflate_span(first + last, row)
        damaged = first + last
        damaged.setbyte(damaged.bytesize - 8, damaged.getbyte(damaged.bytesize - 8) ^ 1)
        assert_raises(OpenTideConstants::ChecksumError) { codec.inflate_span(damaged, row) }
        assert_raises(OpenTideConstants::ChecksumError) { codec.inflate_span(first + last, row.merge("sha256" => "0" * 64)) }
    end

    def test_bgzf_gzi_exact_count_and_monotonic_bounds
        assert_equal [[0, 0], [20, 60]], codec.parse_gzi([1, 20, 60].pack("Q<*"), 80, 100)
        assert_raises(OpenTideConstants::InvalidReleaseError) { codec.parse_gzi([2, 20, 60].pack("Q<*"), 80, 100) }
        assert_raises(OpenTideConstants::InvalidReleaseError) { codec.parse_gzi([1, 0, 60].pack("Q<*"), 80, 100) }
    end

    def test_bgzf_terminal_record_ends_before_standard_eof_member
        raw = JSON.parse(File.read(File.join(FIXTURES, "good/OTC_20991231.2.json"))).fetch("stations").first
        entry = OpenTideConstants::Reader.index_entry(raw, 0, 100)
        identity = { "index_version" => 1, "datestamp" => "20991231.2", "jsonl" => "OTC_20991231.2.jsonl",
                     "jsonl_sha256" => "a" * 64, "jsonl_size" => 101 }
        row = { "station_id" => raw.fetch("station_id"), "offset" => 0, "length" => 100, "sha256" => "b" * 64,
                "bgzf_virtual_offset" => "0", "compressed_offset" => 0, "compressed_length" => 80, "block_count" => 1 }
        directory = identity.merge("bgzf" => { "bytes" => 108 }, "stations" => [row])
        codec.validate_index!(identity.merge("stations" => [entry]), directory, [[0, 0]])
        assert_raises(OpenTideConstants::InvalidReleaseError) do
            codec.validate_index!(identity.merge("stations" => [entry]), directory.merge("stations" => [row.merge("compressed_length" => 109)]), [[0, 0]])
        end
    end

    def test_bgzf_literal_default_and_explicit_eager_legacy_file
        prefix = File.join(FIXTURES, "good/OTC_20991231.2")
        client = OpenTideConstants.new(file: prefix + ".jsonl")
        assert_equal :stream, client.instance_variable_get(:@mode)
        client.close
        assert_raises(OpenTideConstants::InvalidArgumentError) { OpenTideConstants.new(file: prefix + ".json") }
        client = OpenTideConstants.new(file: prefix + ".json", mode: :eager)
        assert client.release.station_count.positive?
    ensure
        client&.close
    end

    def test_bgzf_verification_hashes_complete_bootstrap_without_invented_logical_manifest_row
        doc = JSON.parse(File.read(File.join(FIXTURES, "good/OTC_20991231.2.json")))
        Dir.mktmpdir do |directory|
            path = File.join(directory, "OTC_20991231.2.station-index.json.gz")
            Zlib::GzipWriter.open(path) { |gzip| gzip.write('{"index_version":1}') }
            sha = Digest::SHA256.file(path).hexdigest
            release = OpenTideConstants::Reader.eager_from_doc(doc, files: [], checks: { path => sha })
            assert release.__send__(:verify, { File.basename(path) => sha })
        ensure
            release&.__send__(:close)
        end
    end

    def test_bgzf_complete_local_source_checks_same_open_handle
        Dir.mktmpdir do |directory|
            name = "OTC_20991231.2.jsonl.gz"
            bytes = member("local record\n")
            File.binwrite(File.join(directory, name), bytes)
            metadata = { "bgzf" => { "filename" => name, "bytes" => bytes.bytesize }, "stations" => [] }
            source = codec::Source.new(directory, metadata, { "stations" => [] }, { name => Digest::SHA256.hexdigest(bytes) },
                                       cache: nil, http: nil, url: nil, offline: true, verified: nil)
            assert_kind_of Integer, source.fileno
            source.close
            assert_raises(OpenTideConstants::ChecksumError) do
                codec::Source.new(directory, metadata, { "stations" => [] }, { name => "0" * 64 },
                                  cache: nil, http: nil, url: nil, offline: true, verified: nil)
            end
        ensure
            source&.close
        end
    end

    def test_bgzf_http_range_real_transport_validates_headers_and_body
        server = TestSupport::Server.new do |_path, headers|
            assert_equal "bytes=3-6", headers["range"]
            assert_equal "identity", headers["accept-encoding"]
            [206, { "Content-Range" => "bytes 3-6/20" }, "data"]
        end
        http = OpenTideConstants::HTTP.new(sleeper: ->(_) {})
        assert_equal "data", http.get_range(server.url("/data"), 3, 4, 20)
        server.stop
        [
            [200, {}, "ignored"],
            [206, { "Content-Range" => "bytes 3-6/21" }, "data"],
            [206, { "Content-Range" => "bytes 3-6/20", "Content-Length" => "4" }, "bad"]
        ].each do |response|
            server = TestSupport::Server.new { response }
            assert_raises(OpenTideConstants::NetworkError) { http.get_range(server.url("/data"), 3, 4, 20) }
            server.stop
        end
    ensure
        server&.stop
    end
end

class FormatOneTest < Minitest::Test
    def test_qc_values_requires_nullable_finite_numbers_on_both_paths
        source = File.join(FIXTURES, "good/OTC_20991231.2.json")
        source_pin = Digest::SHA256.file(source).hexdigest
        base = JSON.parse(File.binread(source))
        observations = []
        cases = {
            "container-string" => "bad", "container-number" => 17, "container-boolean" => true,
            "container-false" => false, "container-array" => [], "member-string" => { "value" => "bad" },
            "member-boolean" => { "value" => true }, "member-false" => { "value" => false },
            "member-array" => { "value" => [] }, "member-object" => { "value" => {} },
            "member-overflow" => { "value" => "__OTC_OVERFLOW__" }, "member-huge-integer" => { "value" => 10**400 },
            "missing" => :missing, "null" => nil, "empty" => {},
            "numbers" => { "null" => nil, "zero" => 0, "negative_zero" => -0.0, "negative" => -7, "fraction" => 0.25, "large" => 1e308, "unknown🌊" => 3, "__proto__" => 4 }
        }
        %w[generic-offset constant-set].each do |consumer|
            cases.each do |name, value|
                doc = Marshal.load(Marshal.dump(base))
                station_raw = consumer == "generic-offset" ? doc.fetch("stations").find { |row| row["subordinate_offsets"] } : doc.fetch("stations").first
                parent = consumer == "generic-offset" ? station_raw.fetch("subordinate_offsets") : station_raw.fetch("constant_sets").first
                flag = { "flag" => "time_base", "reason" => "controlled native values witness" }
                flag["values"] = value unless value == :missing
                parent["qc_flags"] = [flag]
                invalid = name.start_with?("container-", "member-")
                Dir.mktmpdir("otc-qc-values") do |directory|
                    prefix = File.join(directory, "OTC_20991231.2")
                    encode = ->(row) { JSON.generate(row).gsub('"__OTC_OVERFLOW__"', "1e400") }
                    File.write(prefix + ".json", encode.call(doc))
                    Zlib::GzipWriter.open(prefix + ".json.gz") { |gzip| gzip.write(encode.call(doc)) }
                    File.write(prefix + ".jsonl", doc.fetch("stations").map { |station| encode.call(station) + "\n" }.join)
                    File.write(prefix + ".meta.json", encode.call(doc.reject { |key, _row| key == "stations" }))
                    names = %w[json json.gz jsonl meta.json].map { |format| prefix + "." + format }
                    File.write(prefix + ".sha256", names.map { |path| "#{Digest::SHA256.file(path).hexdigest}  #{File.basename(path)}\n" }.join)
                    pins = (names + [prefix + ".sha256"]).to_h { |path| [path, Digest::SHA256.file(path).hexdigest] }
                    expected_station = JSON.parse(File.binread(prefix + ".json")).fetch("stations").find { |station| station["station_id"] == station_raw["station_id"] }
                    [["json", :eager], ["json.gz", :eager], ["jsonl", :eager], ["jsonl", :stream]].each do |format, mode|
                        row = { consumer: consumer, case: name, format: format, mode: mode.to_s, expected_invalid: invalid }
                        begin
                            client = OpenTideConstants.new(file: prefix + "." + format, mode: mode)
                            station = client.station(station_raw.fetch("station_id"))
                            qc = consumer == "generic-offset" ? station.subordinate_offsets.qc_flags.first : station.constant_set(parent.fetch("set_id")).qc_flags.first
                            actual = qc.values
                            row[:actual_inspect] = actual.inspect
                            assert_equal expected_station, station.raw
                            unless invalid
                                expected = value == :missing ? nil : value
                                expected.nil? ? assert_nil(actual) : assert_equal(expected, actual)
                                assert (1.0 / actual["negative_zero"]).negative? if name == "numbers"
                            end
                            row[:pass] = !invalid
                        rescue OpenTideConstants::Error => error
                            row[:error_code] = error.code
                            row[:pass] = invalid && error.code == "invalid_release"
                        ensure
                            client&.close
                        end
                        assert pins.all? { |path, digest| Digest::SHA256.file(path).hexdigest == digest }
                        observations << row
                    end
                end
            end
        end
        assert_equal source_pin, Digest::SHA256.file(source).hexdigest
        if (path = ENV["OTC_QC_VALUES_OUTPUT_PATH"])
            File.write(path, JSON.pretty_generate(observations) + "\n")
        end
        assert_empty observations.reject { |row| row[:pass] }
    end

    def test_build_tool_versions_requires_a_nullable_map_of_strings
        source = File.join(FIXTURES, "good/OTC_20991231.2.json")
        source_pin = Digest::SHA256.file(source).hexdigest
        base = JSON.parse(File.binread(source))
        observations = []
        cases = {
            "container-string" => "bad", "container-number" => 17, "container-boolean" => true,
            "container-false" => false, "container-array" => [], "member-null" => { "tool" => nil },
            "member-boolean" => { "tool" => true }, "member-number" => { "tool" => 17 },
            "member-array" => { "tool" => [] }, "member-object" => { "tool" => {} },
            "missing" => :missing, "null" => nil, "empty" => {},
            "strings" => { "ruby" => "3.2.2", "empty" => "", "unknown🌊" => "future" }
        }
        cases.each do |name, value|
            doc = Marshal.load(Marshal.dump(base))
            station_raw = doc.fetch("stations").first
            set_raw = station_raw.fetch("constant_sets").first
            build_raw = set_raw.fetch("provenance").fetch("build")
            value == :missing ? build_raw.delete("tool_versions") : build_raw["tool_versions"] = value
            invalid = name.start_with?("container-", "member-")
            Dir.mktmpdir("otc-tool-versions") do |directory|
                prefix = File.join(directory, "OTC_20991231.2")
                File.write(prefix + ".json", JSON.generate(doc))
                Zlib::GzipWriter.open(prefix + ".json.gz") { |gzip| gzip.write(JSON.generate(doc)) }
                File.write(prefix + ".jsonl", doc.fetch("stations").map { |station| JSON.generate(station) + "\n" }.join)
                File.write(prefix + ".meta.json", JSON.generate(doc.reject { |key, _row| key == "stations" }))
                [["json", :eager], ["json.gz", :eager], ["jsonl", :eager], ["jsonl", :stream]].each do |format, mode|
                    path = prefix + "." + format
                    before = Digest::SHA256.file(path).hexdigest
                    row = { case: name, format: format, mode: mode.to_s, expected_invalid: invalid }
                    begin
                        client = OpenTideConstants.new(file: path, mode: mode)
                        station = client.station(station_raw.fetch("station_id"))
                        set = station.constant_set(set_raw.fetch("set_id"))
                        actual = set.provenance.build.tool_versions
                        row[:actual_value] = actual
                        assert_equal station_raw, station.raw
                        assert_equal set_raw, set.raw
                        unless invalid
                            expected = value == :missing ? nil : value
                            expected.nil? ? assert_nil(actual) : assert_equal(expected, actual)
                        end
                        row[:pass] = !invalid
                    rescue OpenTideConstants::Error => error
                        row[:error_code] = error.code
                        row[:pass] = invalid && error.code == "invalid_release"
                    ensure
                        client&.close
                    end
                    assert_equal before, Digest::SHA256.file(path).hexdigest
                    observations << row
                end
            end
        end
        assert_equal source_pin, Digest::SHA256.file(source).hexdigest
        if (path = ENV["OTC_TOOL_VERSIONS_OUTPUT_PATH"])
            File.write(path, JSON.pretty_generate(observations) + "\n")
        end
        assert_empty observations.reject { |row| row[:pass] }
    end

    def test_build_run_id_requires_a_string_when_present
        source = File.join(FIXTURES, "good/OTC_20991231.2.json")
        source_pin = Digest::SHA256.file(source).hexdigest
        base = JSON.parse(File.binread(source))
        observations = []
        { "number" => 17, "boolean" => true, "array" => [], "object" => {}, "missing" => :missing, "null" => nil, "empty" => "", "string" => "native-run" }.each do |name, value|
            doc = Marshal.load(Marshal.dump(base))
            station_raw = doc.fetch("stations").first
            set_raw = station_raw.fetch("constant_sets").first
            build_raw = set_raw.fetch("provenance").fetch("build")
            value == :missing ? build_raw.delete("run_id") : build_raw["run_id"] = value
            invalid = %w[number boolean array object].include?(name)
            Dir.mktmpdir("otc-run-id") do |directory|
                prefix = File.join(directory, "OTC_20991231.2")
                File.write(prefix + ".json", JSON.generate(doc))
                Zlib::GzipWriter.open(prefix + ".json.gz") { |gzip| gzip.write(JSON.generate(doc)) }
                File.write(prefix + ".jsonl", doc.fetch("stations").map { |station| JSON.generate(station) + "\n" }.join)
                File.write(prefix + ".meta.json", JSON.generate(doc.reject { |key, _row| key == "stations" }))
                [["json", :eager], ["json.gz", :eager], ["jsonl", :eager], ["jsonl", :stream]].each do |format, mode|
                    path = prefix + "." + format
                    before = Digest::SHA256.file(path).hexdigest
                    row = { case: name, format: format, mode: mode.to_s, expected_invalid: invalid }
                    begin
                        client = OpenTideConstants.new(file: path, mode: mode)
                        station = client.station(station_raw.fetch("station_id"))
                        set = station.constant_set(set_raw.fetch("set_id"))
                        actual = set.provenance.build.run_id
                        row[:actual_value] = actual
                        assert_equal station_raw, station.raw
                        assert_equal set_raw, set.raw
                        expected = value == :missing ? nil : value
                        expected.nil? ? assert_nil(actual) : assert_equal(expected, actual)
                        row[:pass] = !invalid
                    rescue OpenTideConstants::Error => error
                        row[:error_code] = error.code
                        row[:pass] = invalid && error.code == "invalid_release"
                    ensure
                        client&.close
                    end
                    assert_equal before, Digest::SHA256.file(path).hexdigest
                    observations << row
                end
            end
        end
        assert_equal source_pin, Digest::SHA256.file(source).hexdigest
        if (path = ENV["OTC_RUN_ID_OUTPUT_PATH"])
            File.write(path, JSON.pretty_generate(observations) + "\n")
        end
        assert_empty observations.reject { |row| row[:pass] }
    end

    def test_unknown_source_type_filter_uses_typed_enum_and_preserves_raw
        path = File.join(FIXTURES, "bad/unknown-enums/OTC_20991231.json")
        raw = JSON.parse(File.read(path)).fetch("stations").find { |station| station["station_id"] == "OTC-T-0016" }
        c = OpenTideConstants.new(file: path, mode: :eager)
        assert_equal ["OTC-T-0016"], c.stations(source_type: :other).map(&:station_id)
        assert_empty c.stations(source_type: "satellite")
        station = c.station("OTC-T-0016")
        assert_equal :other, station.recommended_set.source_type
        assert_equal raw, station.raw
        assert_equal "satellite", station.recommended_set.raw["source_type"]
    ensure
        c&.close
    end

    def open(root, d, ext = "jsonl", mode: :eager)
        OpenTideConstants.new(file: File.join(FIXTURES, root, "OTC_#{d}.#{ext}"), mode: mode)
    end

    def test_reader_too_old_names_both_versions
        %w[json json.gz jsonl].each do |ext|
            err = assert_raises(OpenTideConstants::ReaderTooOldError) { open("reader", "20991231.4", ext) }
            assert_equal "reader_too_old", err.code
            assert_includes err.message, "1.99"
            assert_includes err.message, "format 1.0"
            assert_kind_of OpenTideConstants::Error, err
        end
    end

    def test_no_constants_hidden_by_default
        c = open("v1", "20991231.3")
        st = c.station("OTC-T-0103")
        all = st.constant_sets(include_no_constants: true)
        assert_equal all.size - 1, st.constant_sets.size
        assert(st.constant_sets.none? { |s| s.qc_status == :no_constants })
        assert_raises(OpenTideConstants::InvalidArgumentError) { st.constant_sets(include_no_constants: "yes") }
        assert_nil c.station("OTC-T-0104").recommended_set
    ensure
        c&.close
    end

    def test_stats_sources_count_usable_sets_only
        c = open("v1", "20991231.3")
        stats = c.release.stats
        doc = JSON.parse(File.read(File.join(FIXTURES, "v1", "OTC_20991231.3.json")))
        n_sets = doc.fetch("stations").sum { |s| Array(s["constant_sets"]).size }
        assert_equal n_sets, stats.qc_status.values.sum
        assert stats.qc_status.fetch(:no_constants).positive?
        assert_equal n_sets - stats.qc_status.fetch(:no_constants), stats.source.values.sum
    ensure
        c&.close
    end

    def test_unknown_qc_status_is_other
        c = open("bad/format-minor", "20991231")
        set = c.station("OTC-T-0010").constant_sets.find { |s| s.qc_status == :other }
        refute_nil set
        assert_equal "excluded", set.raw["qc_status"]
    ensure
        c&.close
    end

    # a station whose status the SDK does not know is in no query, and one warning names it.
    def test_unknown_status_is_logged_once_at_load
        lines = []
        logger = Object.new
        logger.define_singleton_method(:warn) { |m| lines << m }
        %i[debug info error].each { |lv| logger.define_singleton_method(lv) { |_m| nil } }
        c = OpenTideConstants.new(file: File.join(FIXTURES, "bad/unknown-status/OTC_20991231.jsonl"), mode: :stream, logger: logger)
        hits = lines.grep(/OTC-T-0016/)
        assert_equal 1, hits.size, lines.inspect
        assert_includes hits.first, '"retired"'
        assert_nil c.station("OTC-T-0016")
        assert_nil c.tombstone("OTC-T-0016")
    ensure
        c&.close
    end

    # a line with no status (or null) is an active station.
    def test_no_status_is_active
        c = open("bad/no-status", "20991231")
        assert_equal :active, c.station("OTC-T-0020").status
        assert_equal :active, c.station("OTC-T-0019").status
    ensure
        c&.close
    end

    def test_typed_annotations
        c = open("good", "20991231.2")
        tb = c.station("OTC-T-0011").constant_sets.map(&:time_base).compact.first
        assert_equal :corrected, tb.code
        assert_equal({ "from" => "utc_mean_start60", "to" => "utc_instant" }, tb.correction)
        assert_equal %w[comparator_kind comparator_id distance_km lag_min detail], tb.evidence.first.keys
        assert tb.frozen? && tb.evidence.frozen?
        noaa = c.station("OTC-T-0001").constant_set("OTC-T-0001/noaa")
        assert_nil noaa.time_base
        b = noaa.provenance.build
        assert_kind_of OpenTideConstants::ProvenanceBuild, b
        assert_equal Time.utc(2099, 12, 31, 6), b.built_at
        flag = c.station("OTC-T-0001").constant_set("OTC-T-0001/gesla-fit").qc_flags.first
        assert_equal [:time_base, "the time base is unverified", nil], [flag.flag, flag.reason, flag.values]
    ensure
        c&.close
    end

    def test_merged_tombstone_redirects
        c = open("good", "20991231.2")
        st = c.require_station("OTC-T-0021")
        assert_equal %w[OTC-T-0022 OTC-T-0021], [st.station_id, st.redirected_from]
        t = c.tombstone("OTC-T-0021")
        assert_equal [:merged, "OTC-T-0022", nil], [t.removed_reason, t.merged_into, t.detail]
    ensure
        c&.close
    end

    def test_citation_and_attribution_use_the_concept_doi
        c = open("good", "20991231.2")
        assert_nil c.release.zenodo_version_doi
        assert_equal "OpenTideConstants contributors (2099). OpenTideConstants, release 20991231.2 [Data set]. " \
                     "https://doi.org/10.5072/zenodo.1", c.release.citation
        assert c.attribution.start_with?("Tidal constants: OpenTideConstants 20991231.2, doi:10.5072/zenodo.1.")
        c.close
        c = open("good", "20991231")
        assert c.release.citation.end_with?("[Data set]. https://data.opentideconstants.org/OTC_20991231.json")
    ensure
        c&.close
    end
end

# an unpaired surrogate escape is invalid_release whatever
# the json gem does with it (json 2.6.3 reads "\ud800S" as "?" and loads).
class LoneSurrogateTest < Minitest::Test
    def check(text)
        OpenTideConstants::Util.no_lone_surrogate!(text)
    end

    def test_lone_surrogates_are_refused
        [%q({"a":"x\ud800y"}), %q({"a":"\uDBFF"}), %q({"a":"\udc00"}), %q({"a":"\ud800\u0041"}),
         %q({"a":"\ud800\ud800\udc00"}), %q({"\ud800":1}), %q({"a":"\\\\\\ud800"})].each do |t|
            assert_raises(OpenTideConstants::InvalidReleaseError, t) { check(t) }
        end
    end

    def test_pairs_and_escaped_backslashes_are_fine
        [%q({"a":"\ud83c\udf0a"}), %q({"a":"\\\\ud800"}), %q({"a":"\\\\\\\\ud800"}), %q({"a":"\u00e9 plain"}),
         %q({"a":"no escapes"})].each do |t|
            assert_nil check(t), t
        end
    end
end

# the timeout is 0.001 to 1e6 seconds in every SDK.
class TimeoutRangeTest < Minitest::Test
    FILE = File.join(FIXTURES, "good", "OTC_20991231.2.jsonl")

    def test_timeout_outside_the_range_is_invalid_argument
        [0, -1, 0.0001, 0.000999, 1e6 + 1, 1e7, Float::NAN, Float::INFINITY, Complex(1, 0)].each do |t|
            assert_raises(OpenTideConstants::InvalidArgumentError, t.inspect) do
                OpenTideConstants.new(file: FILE, timeout: t)
            end
        end
    end

    def test_timeout_at_the_bounds_is_accepted
        [0.001, 1e6, 1, 30].each do |t|
            OpenTideConstants.new(file: FILE, timeout: t).close
        end
    end
end

# The other unit test files (CI runs this file only).
Dir[File.join(__dir__, "test_*.rb")].sort.each do |f|
    # External-source tests run separately with their required artifact environment.
    next if %w[test_core_native.rb test_noaa_historical.rb].include?(File.basename(f))
    require f unless File.expand_path(f) == File.expand_path(__FILE__)
end

# The user and password of a URL never appear in an error message or a log
# line.
class CredentialsRedactedTest < Minitest::Test
    require "logger"
    require "stringio"
    require "tmpdir"

    SECRET = "Pk12S3cretPW".freeze

    def assert_redacted(text)
        refute_includes text, SECRET
        refute_includes text, "otcuser"
        assert_includes text, "***@"
    end

    def test_bad_proxy_option_message
        ["socks5://otcuser:#{SECRET}@proxy.invalid:1080", "otcuser:#{SECRET}@proxy invalid"].each do |proxy|
            e = Dir.mktmpdir do |dir|
                assert_raises(OpenTideConstants::InvalidArgumentError) do
                    OpenTideConstants.new(proxy: proxy, cache_dir: dir)
                end
            end
            assert_redacted(e.message)
        end
    end

    def test_refused_base_url_message_and_log
        buf = StringIO.new
        e = assert_raises(OpenTideConstants::NetworkError) do
            OpenTideConstants::HTTP.new(logger: Logger.new(buf), sleeper: ->(_) {})
                                   .get("http://otcuser:#{SECRET}@127.0.0.1:1/OTC_x.json")
        end
        assert_redacted(e.message)
        assert_includes buf.string, "retry"
        assert_redacted(buf.string)
    end

    def test_any_error_message_is_redacted
        e = OpenTideConstants::CacheError.new("cannot read https://u:#{SECRET}@h.example/x and ftp://a@b/c")
        assert_equal "cannot read https://***@h.example/x and ftp://***@b/c", e.message
    end
end

# commercial_only must be true or false; any other
# value, nil included, is invalid_argument.
class CommercialOnlyTest < Minitest::Test
    KNC = File.join(FIXTURES, "knc", "OTC_20991231.2.jsonl")

    def test_commercial_only_must_be_true_or_false
        [1, 0, "true", nil, :true, [true]].each do |v|
            assert_raises(OpenTideConstants::InvalidArgumentError, v.inspect) do
                OpenTideConstants.new(file: KNC, commercial_only: v)
            end
        end
        c = OpenTideConstants.new(file: KNC, commercial_only: true)
        assert_equal "OTC-T-0181/w-ok", c.station("OTC-T-0181").recommended_set.set_id
        c.close
        c = OpenTideConstants.new(file: KNC, commercial_only: false)
        assert_equal "OTC-T-0181/x-nc", c.station("OTC-T-0181").recommended_set.set_id
        c.close
    end
end
