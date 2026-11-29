require_relative "support"

class RetainedReferenceSelectionTest < Minitest::Test
    include TestSupport

    def reference_document(scenario, reverse: false)
        doc = JSON.parse(File.read(fixture("predict", "OTC_20991231.7.json")))
        station = doc["stations"].find { |row| row["station_id"] == "OTC-P-0035" }
        reference = Marshal.load(Marshal.dump(doc["stations"].find { |row| row["station_id"] == "OTC-P-0001" }))
        reference["station_id"] = "OTC-REVIEW-REF"
        reference.delete("aliases")
        raw = Marshal.load(Marshal.dump(reference["constant_sets"].first))
        selected = Marshal.load(Marshal.dump(raw))
        raw["set_id"] = reference["station_id"] + "/z-raw-first"
        selected["set_id"] = reference["station_id"] + "/a-recommended"
        raw["constituents"].each { |term| term["amplitude_m"] *= 2 }
        [[raw, "RawFirst"], [selected, "SelectedReference"]].each do |model, provider|
            licence = Marshal.load(Marshal.dump(doc["licences"].first))
            licence.merge!("licence_id" => provider, "provider" => provider, "attribution" => provider + " attribution", "commercial_use" => true)
            doc["licences"] << licence
            model["licence_id"] = provider
        end
        reference["constant_sets"] = [raw, selected]
        reference["constant_sets"].reverse! if reverse
        reference["recommended_set_id"] = scenario == :lexical ? nil : selected["set_id"]
        selected["qc_status"] = "flagged" if scenario == :flagged
        selected["fallback"] = { "reason" => "licence_reading", "basis" => "fixture", "otc_finding" => "fixture" } if scenario == :fallback
        if scenario == :commercial
            doc["licences"].find { |licence| licence["licence_id"] == "RawFirst" }.merge!("commercial_use" => false, "restriction" => "noncommercial", "terms_url" => "https://example.com/terms")
            reference["recommended_set_id"] = raw["set_id"]
        end
        doc["stations"] << reference
        offsets = Marshal.load(Marshal.dump(station["subordinate_offsets"]))
        offsets.merge!("reference_station_id" => reference["station_id"], "source" => "retained-check", "source_type" => "gauge", "source_version" => "fixture",
                       "time_offset_high_min" => 0, "time_offset_low_min" => 0, "height_offset_high" => 1, "height_offset_low" => 1)
        station["subordinate_offset_alternatives"] = [{ "offset_id" => station["station_id"] + "/retained", "offsets" => offsets }]
        [doc, station, reference, selected]
    end

    def write_reference_document(doc, mode, dir = tmpdir)
        stem = File.join(dir, "OTC_20991231.7")
        if mode == :eager
            File.write(stem + ".json", JSON.generate(doc))
            stem + ".json"
        else
            File.write(stem + ".meta.json", JSON.generate(doc.reject { |key, _| key == "stations" }))
            File.write(stem + ".jsonl", doc["stations"].map { |row| JSON.generate(row) + "\n" }.join)
            stem + ".jsonl"
        end
    end

    def assert_reference_policy(client, scenario, station, reference, selected)
        sid = station["station_id"]
        expected_visible = ![:flagged, :fallback].include?(scenario)
        [client, client.release].each do |surface|
            assert_equal expected_visible, surface.stations(source: "retained-check").any? { |row| row.station_id == sid }
            policy = { source: "retained-check", include_flagged: true, include_fallback: true }
            assert_includes surface.stations(**policy).map(&:station_id), sid
            times = [0, 6, 12].map { |hour| Time.new(2027, 1, 1, hour, 0, 0, "-08:00") }
            actual = surface.heights_at(sid, times, datum: "chart", offset_id: sid + "/retained")
            expected = surface.heights_at(reference["station_id"], times, datum: "chart", set_id: selected["set_id"])
            assert_equal selected["set_id"], actual.reference_set_id
            assert_equal expected.items.map(&:height_m), actual.items.map(&:height_m)
            attribution = surface.attribution([surface.require_station(sid)])
            assert_includes attribution, "SelectedReference: SelectedReference attribution"
            refute_includes attribution, "RawFirst: RawFirst attribution"
        end
    end

    def test_retained_reference_prediction_discovery_and_attribution_agree
        client = nil
        [:recommended, :flagged, :fallback, :lexical, :commercial].product([:eager, :stream], [false, true]).each do |scenario, mode, reverse|
            doc, station, reference, selected = reference_document(scenario, reverse: reverse)
            client = OpenTideConstants.new(file: write_reference_document(doc, mode), mode: mode,
                                          commercial_only: scenario == :commercial, commercial_basis: :as_published_upstream)
            assert_reference_policy(client, scenario, station, reference, selected)
            client.close
        end
    ensure
        client&.close
    end

    def test_strict_subordinate_attribution_matches_eligible_reference
        [:eager, :stream].product([true, false]).each do |mode, eligible|
            doc, station, reference, selected = reference_document(:recommended)
            selected['fallback'] = { 'reason' => 'licence_reading', 'basis' => 'fixture' }
            reference['constant_sets'].select! { |set| set['set_id'] == selected['set_id'] } unless eligible
            station['constant_sets'] = []
            station['recommended_set_id'] = nil
            station['subordinate_offsets']['reference_station_id'] = reference['station_id']
            station.delete('subordinate_offset_alternatives')
            OpenTideConstants.open(file: write_reference_document(doc, mode), mode: mode, commercial_only: true, commercial_basis: :strict) do |client|
                credit = client.attribution([client.require_station(station['station_id'])])
                refute_includes credit, 'SelectedReference: SelectedReference attribution'
                if eligible
                    assert_includes credit, 'RawFirst: RawFirst attribution'
                else
                    refute_includes credit, 'RawFirst: RawFirst attribution'
                end
            end
        end
    end

    def test_cached_legacy_reference_hydration_keeps_compact_selected_policy
        client = nil
        doc, station, reference, selected = reference_document(:flagged)
        cache = tmpdir
        directory = File.join(cache, "v1", "releases", "20991231.7")
        FileUtils.mkdir_p(directory)
        path = write_reference_document(doc, :stream, directory)
        files = [path, path.sub(/jsonl\z/, "meta.json")].to_h do |file|
            [File.basename(file), { "size" => File.size(file), "sha256" => Digest::SHA256.file(file).hexdigest }]
        end
        File.write(File.join(directory, ".verified"), JSON.generate("datestamp" => "20991231.7", "format_version" => "1.0", "min_reader_version" => "1.0", "files" => files))
        args = { release: "20991231.7", cache_dir: cache, mode: :stream, offline: true }
        OpenTideConstants.new(**args).close
        index_path = File.join(directory, "index-v1.json")
        index = JSON.parse(File.read(index_path))
        entry = index["stations"].find { |row| row["station_id"] == reference["station_id"] }
        entry["sets"].each { |set| set.delete("fallback") }
        File.write(index_path, JSON.generate(index))
        2.times do
            client = OpenTideConstants.new(**args)
            refute_includes client.stations(source: "retained-check").map(&:station_id), station["station_id"]
            release = client.release
            refute release.instance_variable_get(:@station_cache).key?(reference["station_id"])
            hydrated = release.instance_variable_get(:@state).fetch(:policy_entries).fetch(reference["station_id"])
            assert_equal selected["set_id"], hydrated.eff_id
            assert hydrated.sets.all? { |set| !set.key?("constituents") }
            assert_nil hydrated.station
            assert_reference_policy(client, :flagged, station, reference, selected)
            client.close
        end
    ensure
        client&.close
    end
end
