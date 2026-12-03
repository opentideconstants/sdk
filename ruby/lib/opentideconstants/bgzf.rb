require "json"
require "zlib"
require "digest"
require "stringio"

class OpenTideConstants
    # Private logical JSONL source. Only complete bootstrap files and exact
    # authenticated records enter the shared cache; a Range is never a file receipt.
    module BGZF
        HEX = /\A[0-9a-f]{64}\z/.freeze
        # A record read over the network brings at most this many uncached
        # records that the running query reads next (Source#hint), in
        # multi-range requests; compressed spans closer than MERGE_GAP bytes
        # are read as one range.
        BATCH_RECORDS = 64
        MERGE_GAP = 16 << 10
        module_function

        def names(d)
            prefix = "OTC_#{d}"
            ["#{prefix}.jsonl.gz", "#{prefix}.jsonl.gz.gzi", "#{prefix}.station-index.json.gz",
             "#{prefix}.index-v1.json.gz", "#{prefix}.meta.json"]
        end

        def declared?(rows, d)
            rows.key?("OTC_#{d}.station-index.json.gz") || rows.key?("OTC_#{d}.jsonl.gz.gzi")
        end

        def parse_gzi(bytes, physical_size, logical_size)
            raise InvalidReleaseError, "bad BGZF GZI byte count" unless bytes.bytesize >= 8
            count = bytes.unpack1("Q<")
            raise InvalidReleaseError, "bad BGZF GZI byte count" unless bytes.bytesize == 8 + count * 16
            starts = [[0, 0]]
            bytes.unpack("Q<*").drop(1).each_slice(2) do |physical, logical|
                unless physical > starts.last[0] && logical > starts.last[1] && physical < physical_size && logical < logical_size
                    raise InvalidReleaseError, "BGZF GZI offsets are not increasing within the source"
                end
                starts << [physical, logical]
            end
            starts
        end

        # Discovery is immutable. Intern its repeated strings rather than
        # retaining independent copies of each constituent and enum value.
        def parse_bootstrap_json(text)
            raise InvalidReleaseError, "not valid UTF-8" unless text.valid_encoding?
            Util.no_lone_surrogate!(text)
            JSON.parse(text, freeze: true)
        rescue JSON::ParserError, EncodingError => error
            raise InvalidReleaseError, "invalid BGZF bootstrap JSON: #{error.message[0, 200]}"
        end

        def inflate_span(bytes, row)
            position = 0
            count = 0
            skip = row.fetch("bgzf_virtual_offset").to_i % 65_536
            record = +"".b
            while position < bytes.bytesize
                header = bytes.byteslice(position, 12)
                unless header && header.bytesize == 12 && header.byteslice(0, 4) == "\x1f\x8b\x08\x04".b
                    raise InvalidReleaseError, "invalid BGZF member header"
                end
                extra_size = header.byteslice(10, 2).unpack1("v")
                extra = bytes.byteslice(position + 12, extra_size)
                raise InvalidReleaseError, "truncated BGZF extra header" unless extra && extra.bytesize == extra_size
                cursor = 0
                member_size = nil
                while cursor + 4 <= extra_size
                    tag = extra.byteslice(cursor, 2)
                    length = extra.byteslice(cursor + 2, 2).unpack1("v")
                    raise InvalidReleaseError, "bad BGZF extra field" if cursor + 4 + length > extra_size
                    if tag == "BC"
                        raise InvalidReleaseError, "duplicate or invalid BGZF BC field" if member_size || length != 2
                        member_size = extra.byteslice(cursor + 4, 2).unpack1("v") + 1
                    end
                    cursor += 4 + length
                end
                unless cursor == extra_size && member_size && member_size >= 12 + extra_size + 8 && member_size <= 65_536
                    raise InvalidReleaseError, "missing or invalid BGZF block size"
                end
                member = bytes.byteslice(position, member_size)
                raise InvalidReleaseError, "truncated BGZF member" unless member && member.bytesize == member_size
                gzip = Zlib::GzipReader.new(StringIO.new(member))
                begin
                    decoded = gzip.read(65_537)
                    raise InvalidReleaseError, "BGZF member exceeds 65536 decoded bytes" if decoded.bytesize > 65_536
                    raise InvalidReleaseError, "BGZF member has trailing bytes" unless gzip.eof? && gzip.unused.to_s.empty?
                ensure
                    gzip.close
                end
                if count.zero?
                    raise InvalidReleaseError, "BGZF virtual offset exceeds its block" if skip >= decoded.bytesize
                    decoded = decoded.byteslice(skip..)
                end
                remaining = row.fetch("length") - record.bytesize
                record << decoded.byteslice(0, remaining) if remaining.positive?
                count += 1
                position += member_size
            end
            unless count == row.fetch("block_count") && record.bytesize == row.fetch("length")
                raise InvalidReleaseError, "BGZF record span does not match the directory"
            end
            Reader.check_bytes!("BGZF station record", record, row.fetch("sha256"))
            record
        rescue Zlib::Error => error
            raise ChecksumError.new("invalid BGZF member: #{error.message}", file: "BGZF station record", expected: row["sha256"], actual: nil)
        end

        def read_bootstrap(dir, d, rows, verified: nil, cache: nil, supplied_index: nil, index_presence: nil, on_index: nil)
            archive, gzi_name, directory_name, discovery_name, meta_name = names(d)
            names(d).each do |name|
                unless rows[name].is_a?(String) && rows[name].match?(HEX)
                    raise ChecksumError.new("#{name} is not listed in OTC_#{d}.sha256", file: name, expected: nil, actual: nil)
                end
            end
            names(d).drop(1).each do |name|
                if verified && verified.dig("files", name, "sha256") != rows[name]
                    raise ChecksumError.new("#{name}: manifest differs from .verified", file: File.join(dir, name), expected: verified.dig("files", name, "sha256"), actual: rows[name])
                end
            end
            directory = parse_bootstrap_json(Reader.gunzip(File.join(dir, directory_name), rows[directory_name]))
            bgzf = directory.fetch("bgzf")
            provenance = directory.fetch("provenance")
            unless directory["index_version"] == 1 && directory["datestamp"] == d && directory["jsonl"] == "OTC_#{d}.jsonl" &&
                   directory["jsonl_sha256"].is_a?(String) && directory["jsonl_sha256"].match?(HEX) &&
                   directory["jsonl_size"].is_a?(Integer) && directory["jsonl_size"].positive? &&
                   bgzf["filename"] == archive && bgzf["gzi_filename"] == gzi_name &&
                   bgzf["sha256"] == rows[archive] && bgzf["gzi_sha256"] == rows[gzi_name] &&
                   bgzf["bytes"].is_a?(Integer) && bgzf["bytes"].positive? && provenance["metadata_sha256"] == rows[meta_name] &&
                   provenance["existing_index_sha256"].is_a?(String) && provenance["existing_index_sha256"].match?(HEX)
                raise InvalidReleaseError, "BGZF directory identity does not match the release"
            end
            decoded = Reader.gunzip(File.join(dir, discovery_name), rows[discovery_name])
            Reader.check_bytes!(File.join(dir, discovery_name), decoded, provenance["existing_index_sha256"])
            index = parse_bootstrap_json(decoded)
            if supplied_index && (supplied_index != index || index_presence && index_presence.any? { |key, present| index.key?(key) != present })
                raise OpenTideConstants.const_get(:Canonical, false)::Unimplemented.new("authenticate_station_index mismatched authenticated BGZF index")
            end
            index_path = File.join(dir, "index-v1.json")
            cache.write_atomic(index_path, decoded) if cache && (!File.file?(index_path) || Digest::SHA256.file(index_path).hexdigest != provenance["existing_index_sha256"])
            decoded = nil
            GC.start
            meta = parse_bootstrap_json(Reader.read_text(File.join(dir, meta_name), rows[meta_name]))
            Release.check_format!(meta)
            raise InvalidReleaseError, "BGZF metadata datestamp differs" unless meta.dig("release", "datestamp") == d
            gzi_bytes = File.binread(File.join(dir, gzi_name))
            Reader.check_bytes!(gzi_name, gzi_bytes, rows[gzi_name])
            starts = parse_gzi(gzi_bytes, bgzf["bytes"], directory["jsonl_size"])
            validate_index!(index, directory, starts)
            on_index&.call(index)
            [directory, index, meta]
        rescue KeyError, TypeError, NoMethodError => error
            raise InvalidReleaseError, "invalid BGZF bootstrap: #{error.message}"
        rescue SystemCallError, IOError => error
            raise FileError.new("cannot read BGZF bootstrap: #{error.message}", path: dir)
        end

        def validate_index!(index, directory, starts)
            unless %w[index_version datestamp jsonl jsonl_sha256 jsonl_size].all? { |key| index[key] == directory[key] } &&
                   (!index.key?("discovery_index_version") || index["discovery_index_version"] == 1) && index["stations"].is_a?(Array)
                raise InvalidReleaseError, "BGZF discovery identity differs from directory"
            end
            profile = Reader.index_profile(index["stations"])
            unless profile && index["stations"].all? { |entry| Reader.index_entry_ok?(entry, profile: profile) }
                raise InvalidReleaseError, "invalid BGZF discovery entry"
            end
            entries = directory["stations"]
            unless entries.is_a?(Array) && entries.length == index["stations"].length
                raise InvalidReleaseError, "BGZF directory coverage differs from discovery"
            end
            by_id = {}
            previous_end = -1
            index["stations"].each do |entry|
                offset, length = entry.values_at("offset", "length")
                unless offset.is_a?(Integer) && length.is_a?(Integer) && length.positive? && offset > previous_end && offset + length <= directory["jsonl_size"] && !by_id.key?(entry["station_id"])
                    raise InvalidReleaseError, "invalid BGZF logical index span"
                end
                previous_end = offset + length
                by_id[entry["station_id"]] = entry
            end
            seen = {}
            entries.each do |row|
                entry = row.is_a?(Hash) && by_id[row["station_id"]]
                unless entry && !seen[row["station_id"]] && %w[offset length].all? { |key| row[key] == entry[key] } && row["sha256"].is_a?(String) && row["sha256"].match?(HEX) &&
                       %w[compressed_offset compressed_length block_count].all? { |key| row[key].is_a?(Integer) } && row["compressed_length"].positive? && row["block_count"].positive? &&
                       row["bgzf_virtual_offset"].is_a?(String) && row["bgzf_virtual_offset"].match?(/\A(?:0|[1-9][0-9]*)\z/)
                    raise InvalidReleaseError, "invalid BGZF station directory row"
                end
                first = starts.bsearch_index { |pair| pair[1] > row["offset"] }
                first = first ? first - 1 : starts.length - 1
                last = starts.bsearch_index { |pair| pair[1] >= row["offset"] + row["length"] } || starts.length
                # GZI omits the terminal EOF member. The authenticated final
                # row ends at the last data member, before that EOF marker.
                finish = last < starts.length ? starts[last][0] : row["compressed_offset"] + row["compressed_length"]
                virtual = starts[first][0] * 65_536 + row["offset"] - starts[first][1]
                unless row["compressed_offset"] == starts[first][0] && row["compressed_length"] == finish - starts[first][0] &&
                       finish <= directory["bgzf"]["bytes"] && row["block_count"] == last - first &&
                       row["bgzf_virtual_offset"].to_i == virtual && virtual <= (2**64 - 1)
                    raise InvalidReleaseError, "BGZF station span disagrees with GZI"
                end
                seen[row["station_id"]] = true
            end
        end

        def load(dir, d, rows:, mode:, files:, checks:, cache: nil, http: nil, url: nil, offline: true, verified: nil,
                 zenodo_version_doi: nil, logger: nil, commercial_only: false, commercial_basis: :strict, historical_offsets_policy: :fallback,
                 supplied_index: nil, index_presence: nil, on_index: nil, canonical: nil, bootstrap: nil)
            if bootstrap
                # One acquisition hands off exactly its authenticated documents.
                # Clear the caller's handoff so consumed index rows can be freed.
                directory, index, meta, admitted_rows = bootstrap
                bootstrap.clear
                unless admitted_rows == rows && names(d).drop(1).all? { |name| verified&.dig("files", name, "sha256") == rows[name] }
                    raise InvalidReleaseError, "BGZF acquisition handoff differs from current receipt"
                end
            else
                directory, index, meta = read_bootstrap(dir, d, rows, verified: verified, cache: cache,
                                                       supplied_index: supplied_index, index_presence: index_presence, on_index: on_index)
            end
            profile = Reader.index_profile(index["stations"])
            source = Source.new(dir, directory, index, rows, cache: cache, http: http, url: url, offline: offline, verified: verified,
                                profile: profile)
            constituent_rows = {}
            entries = index["stations"].dup
            # The source and Release share comparison views. Retaining the
            # decoded index hashes as well would keep a second discovery graph.
            index = directory = nil
            stations = Enumerator.new do |yielded|
                entries.each_index do |position|
                    entry = entries[position]
                    entries[position] = nil
                    view = source.bind_entry(entry)
                    raw = if mode == :eager
                              source.seek(entry["offset"])
                              Reader.parse_json(source.read(entry["length"]).force_encoding(Encoding::UTF_8))
                          else
                              Reader.raw_from_index(entry, source, profile: profile, constituent_rows: constituent_rows)
                          end
                    yielded << [raw, entry["offset"], entry["length"], view]
                end
            end
            release = Release.new(meta: meta, stations: stations, mode: mode, files: files, checks: checks, io: mode == :stream ? source : nil,
                                  zenodo_version_doi: zenodo_version_doi, logger: logger, commercial_only: commercial_only,
                                  commercial_basis: commercial_basis, historical_offsets_policy: historical_offsets_policy)
            release
        ensure
            source&.close if mode != :stream || release.nil?
        end

        class Source
            attr_reader :path

            def initialize(dir, directory, index, rows, cache:, http:, url:, offline:, verified:, profile: Reader.index_profile(index["stations"]))
                @dir, @cache, @http, @url, @offline = dir, cache, http, url, offline
                @path = File.join(dir, directory["bgzf"]["filename"])
                @total = directory["bgzf"]["bytes"]
                @rows = directory["stations"].to_h { |row| [row["offset"], row] }
                @views = {}
                @profile = profile
                @closed = false
                @position = 0
                @hint_key = :"opentideconstants_hint_#{object_id}"
                archive_name = File.basename(@path)
                if File.file?(@path) && (!verified || verified.dig("files", archive_name, "sha256") == rows[archive_name])
                    @file = File.open(@path, "rb")
                    digest = Digest::SHA256.new
                    while (chunk = @file.read(1 << 16))
                        digest << chunk
                    end
                    unless @file.size == @total && digest.hexdigest == rows[archive_name]
                        raise ChecksumError.new("BGZF archive SHA-256 mismatch", file: @path, expected: rows[archive_name], actual: digest.hexdigest)
                    end
                    @file.rewind
                end
            rescue Exception
                @file&.close
                raise
            end

            def seek(position)
                @position = position
                0
            end

            # One query's hint: the record offsets it reads, in order, and how
            # many records one batch may hold.
            Hint = Struct.new(:offsets, :at, :window, :cursor)

            # The record offsets that the calling thread's query reads, in
            # order; [] when it is done. A network read of one of them also
            # reads up to window - 1 uncached ones after it, so a discovery
            # query needs few requests. Returns the hint, whose window the
            # query narrows as it finds stations, or nil.
            def hint(offsets, window = BATCH_RECORDS)
                offsets = offsets.select { |o| @rows.key?(o) }
                at = {}
                offsets.each_with_index { |o, i| at[o] ||= i }
                Thread.current[@hint_key] = offsets.empty? ? nil : Hint.new(offsets, at, window, 0)
            end

            def bind_entry(entry)
                @views[entry["offset"]] = Reader.line_view(entry, profile: @profile)
            end

            def fileno
                @file&.fileno
            end

            def closed?
                @closed
            end

            def close
                @closed = true
                @file&.close unless @file&.closed?
            end

            def read(length)
                raise FileError.new("the release is closed", path: @path) if @closed
                row = @rows[@position]
                raise InvalidReleaseError, "BGZF read is not an indexed record" unless row && row["length"] == length
                record_path = record_path(row)
                cached = cached_record(record_path, row)
                return cached if cached
                if @cache
                    result = nil
                    @cache.with_lock(@dir) do
                        result = cached_record(record_path, row) || acquire_record(row)
                        @cache.write_atomic(record_path, result) unless File.file?(record_path)
                    end
                    result
                else
                    acquire_record(row)
                end
            end

            def cached_record(path, row)
                return nil unless File.file?(path)
                record = File.binread(path)
                validate_record(record, row)
            rescue ChecksumError
                raise if @offline
                @cache ? @cache.remove_file(path) : File.delete(path)
                nil
            end

            def acquire_record(row)
                bytes = if @file
                            @file.seek(row["compressed_offset"])
                            @file.read(row["compressed_length"])
                        else
                            raise OfflineError, "offline and station #{row['station_id']} is not cached" if @offline || !@http
                            fetch(row)
                        end
                validate_record(BGZF.inflate_span(bytes, row), row)
            end

            def record_path(row)
                File.join(@dir, "station-records", "#{row['sha256']}.json")
            end

            # The uncached hinted rows after row (or after the last hinted
            # read), at most window - 1 of them.
            def following(row)
                hint = Thread.current[@hint_key]
                return [] unless hint
                at = hint.at[row["offset"]]
                at ? hint.cursor = at : at = hint.cursor
                out = []
                seen = { row["offset"] => true }
                hint.offsets.drop(at).each do |offset|
                    break if out.size + 1 >= hint.window
                    next if seen[offset]
                    seen[offset] = true
                    other = @rows[offset]
                    out << other unless File.file?(record_path(other))
                end
                out
            end

            # The compressed span of row. The uncached hinted records after it
            # come in the same requests; each is checked as a single read is
            # and cached. One that fails its check is not cached: the read
            # that needs it fetches it again and raises.
            def fetch(row)
                batch = @cache ? [row] + following(row) : [row]
                return @http.get_range(@url, row["compressed_offset"], row["compressed_length"], @total) if batch.size == 1
                merged = []
                batch.sort_by { |r| r["compressed_offset"] }.each do |r|
                    start = r["compressed_offset"]
                    finish = start + r["compressed_length"]
                    if merged.any? && start <= merged.last[1] + MERGE_GAP
                        merged.last[1] = [merged.last[1], finish].max
                    else
                        merged << [start, finish]
                    end
                end
                got = @http.get_ranges(@url, merged.map { |a, b| [a, b - a] }, @total)
                span = lambda do |r|
                    a = merged.reverse_each.find { |m| m[0] <= r["compressed_offset"] }[0]
                    got.fetch(a).byteslice(r["compressed_offset"] - a, r["compressed_length"])
                end
                batch.drop(1).each do |other|
                    record = begin
                        validate_record(BGZF.inflate_span(span.call(other), other), other)
                    rescue ChecksumError, InvalidReleaseError
                        next
                    end
                    path = record_path(other)
                    @cache.write_atomic(path, record) unless File.file?(path)
                end
                span.call(row)
            end

            def validate_record(record, row)
                unless record.bytesize == row["length"]
                    raise ChecksumError.new("BGZF station record length differs", file: row["station_id"], expected: row["sha256"], actual: Digest::SHA256.hexdigest(record))
                end
                Reader.check_bytes!(row["station_id"], record, row["sha256"])
                raw = Reader.parse_json(record.dup.force_encoding(Encoding::UTF_8))
                view = @views.fetch(row["offset"])
                summary = raw.is_a?(Hash) && Reader.index_entry(raw, row["offset"], row["length"])
                if summary && summary["kind"].nil? && raw["type"] == "subordinate" && summary["reference_station_id"]
                    # Release validates the reference-derived kind at admission
                    # and resolves it again when comparing the complete line.
                    summary["kind"] = view["kind"]
                end
                unless summary && raw["station_id"] == row["station_id"] &&
                       Reader.line_view(summary, presence: view["presence"]) == view
                    raise InvalidReleaseError, "BGZF source record differs from discovery index"
                end
                record
            end
        end
    end
    private_constant :BGZF
end
