require_relative "support"

class NoaaEventsDatumTest < Minitest::Test
    include TestSupport

    def test_public_discovery_types_are_frozen
        binding = OpenTideConstants::DatumPredictionBinding.new(chart_datum: nil, status: "unbound", limitations: ["model_zero_not_bound_to_chart_datum"])
        result = OpenTideConstants::DatumSources.new(station_id: "station", selected_set_id: nil, prediction_binding: binding, declarations: [], alternative_paths: [])
        assert result.frozen?
        assert result.prediction_binding.limitations.frozen?
        assert_equal %w[alternative_paths declarations prediction_binding selected_set_id station_id], result.to_h.keys.sort
        assert_equal "unbound", result.to_h.dig("prediction_binding", "status")
    end

    def selector_client(**options)
        document = JSON.parse(File.read(fixture("predict", "OTC_20991231.7.json")))
        station = station_in(document, "OTC-P-0035")
        model = Marshal.load(Marshal.dump(station_in(document, "OTC-P-0001")["constant_sets"].first))
        model.merge!("set_id" => "OTC-P-0035/fes2022", "source" => "fes2022", "source_type" => "model", "qc_status" => "flagged",
            "qc_flags" => [{"flag" => "fallback:reliability_withheld"}], "fallback" => {"reason" => "reliability_withheld"})
        model["datum"] = {"zero" => "harmonic_mean", "named" => {}, "basis" => {}}
        station.merge!("constant_sets" => [model], "recommended_set_id" => model["set_id"], "recommended_is_fallback" => true)
        yield document, station, model if block_given?
        path = File.join(tmpdir, "OTC_20991231.7.json")
        File.write(path, JSON.generate(document))
        OpenTideConstants.new(file: path, mode: :eager, **options)
    end

    def test_event_selection_preserves_explicitness_and_continuous_values
        client = selector_client
        window = {start: Time.new(2027, 1, 1, 0, 0, 0, "-08:00"), stop: Time.new(2027, 1, 2, 0, 0, 0, "-08:00")}
        id = "OTC-P-0035"
        assert_equal "noaa", client.extremes(id, **window).source
        assert_equal "noaa", client.release.extremes(id, **window).source
        assert_equal "fes2022", client.extremes(id, **window, set_id: "#{id}/fes2022").source
        assert_equal "fes2022", client.extremes(id, **window, profile: "observed-best").source
        assert_equal "fes2022", client.extremes(id, **window, profile: "official").source
        times = [window[:start], window[:start] + 600]
        assert_equal client.heights_at(id, times, set_id: "#{id}/fes2022").items.map(&:height_m), client.heights_at(id, times).items.map(&:height_m)
        assert_raises(OpenTideConstants::DatumUnavailableError) { client.heights_at(id, times, datum: "chart") }
        assert_raises(OpenTideConstants::InvalidArgumentError) { client.extremes(id, **window, set_id: "bad", offset_id: "bad") }
        assert_raises(OpenTideConstants::InvalidArgumentError) { client.datum_sources(id, set_id: "bad") }
    ensure
        client&.close
    end

    def test_actual_implicit_profile_binding_keeps_precedence
        client = selector_client do |_, station, model|
            station["prediction_profiles"] = %w[observed-best official].to_h { |name| [name, {"set_id" => model["set_id"], "selection_status" => "unmeasured"}] }
        end
        result = client.extremes("OTC-P-0035", start: Time.at(1_800_000_000), stop: Time.at(1_800_000_600))
        assert_equal "fes2022", result.source
        assert_equal "observed-best", result.resolved_profile
    ensure
        client&.close
    end

    def test_event_selector_requires_each_recommendation_condition
        client = nil
        changes = [
            ->(station, _) { station["type"] = "reference" },
            ->(_, model) { model["source"] = "another-model" },
            ->(_, model) { model["source_type"] = "official" },
            ->(_, model) { model["qc_status"] = "ok" },
            ->(_, model) { model.delete("fallback") },
            ->(station, _) { station["recommended_is_fallback"] = false }
        ]
        changes.each do |change|
            client = selector_client { |_, station, model| change.call(station, model) }
            result = client.extremes("OTC-P-0035", start: Time.at(1_800_000_000), stop: Time.at(1_800_000_600))
            assert_equal :harmonic, result.method
            assert_equal "OTC-P-0035/fes2022", result.set_id
            client.close
        end
    ensure
        client&.close
    end

    def test_default_event_route_preserves_reference_guards
        client = nil
        cases = [
            [OpenTideConstants::ReferenceUnavailableError, ->(reference) { reference["source"] = "another-source" }],
            [OpenTideConstants::ReferenceUnavailableError, ->(reference) { reference["qc_status"] = "suspect" }],
            [OpenTideConstants::UnsupportedConventionError, ->(reference) { reference["convention_id"] = "predict-tamura-v1" }],
            [OpenTideConstants::DatumUnavailableError, ->(reference) { reference["datum"].delete("chart_datum") }]
        ]
        cases.each do |error, change|
            client = selector_client do |document, _, _|
                change.call(station_in(document, "OTC-P-0001")["constant_sets"].first)
            end
            assert_raises(error) { client.extremes("OTC-P-0035", start: Time.at(1_800_000_000), stop: Time.at(1_800_000_600)) }
            client.close
        end
    ensure
        client&.close
    end

    def test_reference_and_explicit_discovery_keep_commercial_guards
        client = selector_client(commercial_only: true) do |document, _, _|
            document["licences"].find { |licence| licence["licence_id"] == "gesla-derived" }.merge!("commercial_use" => false, "restriction" => "Noncommercial", "terms_url" => "https://example.invalid/terms", "spdx" => "LicenseRef-Noncommercial")
            station_in(document, "OTC-P-0001")["constant_sets"].first["licence_id"] = "gesla-derived"
        end
        assert_raises(OpenTideConstants::ReferenceUnavailableError) do
            client.extremes("OTC-P-0035", start: Time.at(1_800_000_000), stop: Time.at(1_800_000_600))
        end
        client.close
        client = selector_client(commercial_only: true) do |document, _, model|
            document["licences"].find { |licence| licence["licence_id"] == "gesla-derived" }.merge!("commercial_use" => false, "restriction" => "Noncommercial", "terms_url" => "https://example.invalid/terms", "spdx" => "LicenseRef-Noncommercial")
            model["licence_id"] = "gesla-derived"
        end
        assert_raises(OpenTideConstants::InvalidArgumentError) { client.datum_sources("OTC-P-0035", set_id: "OTC-P-0035/fes2022") }
        result = client.datum_sources("OTC-P-0035")
        assert result.alternative_paths.any? { |path| path.set_id == "OTC-P-0035/fes2022" }
    ensure
        client&.close
    end

    def test_discovery_keeps_original_candidates_and_set_filtering
        candidates = [{"kind" => "published", "units" => "hours", "values" => {"hwi" => 2.0}},
            {"kind" => "published", "units" => "unknown", "values" => {"datum" => 3.0}},
            {"kind" => "published", "units" => "hours", "values" => {"hwi" => 2.0}}]
        client = selector_client do |_, station, model|
            station["source_records"] = [{"source" => "noaa", "source_record_id" => "source", "source_version" => "version",
                "licence_id" => "noaa", "role" => "metadata", "disposition" => "metadata_only", "published_set_ids" => [model["set_id"]],
                "provenance" => {"input_sha256" => [], "inventory_sha256" => "test"}, "retained_datums" => candidates,
                "original_metadata" => {"DATUM INFORMATION" => "Station Datum", "harmonic_models_json" => JSON.generate([{"datum" => model["datum"]}])}}]
        end
        result = client.datum_sources("OTC-P-0035", set_id: "OTC-P-0035/fes2022")
        retained = result.declarations.select { |declaration| declaration.field_path.include?("retained_datums") }
        assert_equal candidates, retained.map(&:candidate)
        assert retained.all? { |declaration| declaration.scope == "station" && declaration.set_id.nil? }
        assert_equal "unbound", result.prediction_binding.status
        assert_equal ["model_zero_not_bound_to_chart_datum"], result.prediction_binding.limitations
        assert result.declarations.any? { |declaration| declaration.field_path.end_with?("[\"harmonic_models_json\"]::json[0][\"datum\"]") }
        assert_equal "Station Datum", result.declarations.find { |declaration| declaration.field_path.end_with?("[\"DATUM INFORMATION\"]") }.candidate
        assert_raises(FrozenError) { retained.first.candidate["values"]["hwi"] = 5 }
        assert_equal %w[offset set], result.alternative_paths.map(&:kind).sort
        assert_raises(OpenTideConstants::InvalidArgumentError) { client.datum_sources(Object.new) }
        other = selector_client
        assert_raises(OpenTideConstants::InvalidArgumentError) { other.datum_sources(client.station("OTC-P-0035")) }
        client.close
        assert_raises(OpenTideConstants::FileError) { client.datum_sources("OTC-P-0035") }
    ensure
        client&.close
        other&.close
    end

    def test_candidate_scope_requires_unique_exact_source_ownership
        client = nil
        [false, true].each do |mismatch|
            client = selector_client do |_, station, model|
                candidate = {"set_id" => model["set_id"], "source_record_id" => model["source_record_id"],
                    "input_binding" => {"set_id" => model["set_id"]}, "units" => "unknown"}
                station["source_records"] = [{"source" => model["source"], "source_record_id" => model["source_record_id"],
                    "source_version" => mismatch ? "older" : model["source_version"], "licence_id" => "noaa", "role" => "metadata",
                    "disposition" => "metadata_only", "published_set_ids" => [model["set_id"]],
                    "provenance" => {"input_sha256" => [], "inventory_sha256" => "test"}, "retained_datums" => [candidate]}]
            end
            result = client.datum_sources("OTC-P-0035")
            candidate = result.declarations.find { |declaration| declaration.field_path.include?("retained_datums") }
            assert_equal mismatch ? "station" : "set", candidate.scope
            set_datum = result.declarations.find { |declaration| declaration.field_path.start_with?("$[\"constant_sets\"]") }
            mismatch ? assert_nil(set_datum.disposition) : assert_equal("metadata_only", set_datum.disposition)
            assert_equal client.station("OTC-P-0035").constant_sets.first.raw["provenance"], set_datum.provenance
            client.close
        end
    ensure
        client&.close
    end

    def test_binding_uses_only_selected_raw_datum_and_chart_qualifications
        client = nil
        [[], ["source qualification"]].each do |flags|
            client = selector_client do |document, _, model|
                model["datum"] = Marshal.load(Marshal.dump(station_in(document, "OTC-P-0001")["constant_sets"].first["datum"]))
                model["datum"]["basis"]["mllw"]["flags"] = flags
                model["datum"]["basis"]["lat"]["flags"] = ["unrelated named datum"]
            end
            result = client.datum_sources("OTC-P-0035")
            assert_equal flags.empty? ? "bound" : "qualified", result.prediction_binding.status
            assert_equal flags, result.prediction_binding.limitations
            assert_equal "mllw", result.prediction_binding.chart_datum
            qualifications = result.alternative_paths.first.qualifications
            assert qualifications.all? { |entry| entry.keys.sort == %w[field_path value] }
            assert_equal "$[\"constant_sets\"][0][\"qc_status\"]", qualifications.first["field_path"]
            assert_equal "flagged", qualifications.first["value"]
            client.close
        end
    ensure
        client&.close
    end

    def test_stored_offset_routes_preserve_order_and_explicit_set_filtering
        client = selector_client do |_, station, _|
            original = station.fetch("subordinate_offsets")
            station["subordinate_offset_alternatives"] = %w[first second].map do |name|
                {"offset_id" => "#{station['station_id']}/stored/#{name}", "offsets" => Marshal.load(Marshal.dump(original))}
            end
        end
        station = client.station("OTC-P-0035")
        result = client.datum_sources(station)
        routes = result.alternative_paths.select { |path| path.kind == "offset" }
        assert_equal [station.subordinate_offsets.offset_id, "OTC-P-0035/stored/first", "OTC-P-0035/stored/second"], routes.map(&:offset_id)
        declarations = result.declarations.select { |declaration| declaration.scope == "offset" }
        assert_equal ["$[\"subordinate_offsets\"][\"datum\"]", "$[\"subordinate_offset_alternatives\"][0][\"offsets\"][\"datum\"]", "$[\"subordinate_offset_alternatives\"][1][\"offsets\"][\"datum\"]"], declarations.map(&:field_path)
        assert declarations.all? { |declaration| declaration.candidate == station.raw.dig("subordinate_offsets", "datum") }
        filtered = client.datum_sources(station, set_id: "OTC-P-0035/fes2022")
        assert_empty filtered.declarations.select { |declaration| declaration.scope == "offset" }
        assert_equal result.alternative_paths.map(&:to_h), filtered.alternative_paths.map(&:to_h)
        assert_equal result.prediction_binding.to_h, filtered.prediction_binding.to_h
    ensure
        client&.close
    end

    def test_shared_fixture_event_defaults_and_continuous_selection
        path = File.join(tmpdir, "OTC_20991231.7.json")
        FileUtils.cp(File.join(ROOT, "tests", "noaa-events-datum.json"), path)
        client = OpenTideConstants.new(file: path, mode: :eager)
        station = client.station("OTC-P-0035")
        window = {start: Time.new(2027, 1, 1, 0, 0, 0, "-08:00"), stop: Time.new(2027, 1, 2, 0, 0, 0, "-08:00")}
        events = client.extremes(station, **window)
        explicit = client.extremes(station, **window, offset_id: station.subordinate_offsets.offset_id)
        assert_equal "noaa", events.source
        assert_equal :folded_offsets, events.method
        assert_equal 4, events.items.length
        assert_equal explicit.items.map { |item| [item.time, item.type, item.height_m] }, events.items.map { |item| [item.time, item.type, item.height_m] }
        assert_equal events.items.map(&:height_m), client.release.extremes(station, **window).items.map(&:height_m)
        assert_equal "fes2022", client.extremes(station, **window, set_id: "OTC-P-0035/fes2022").source
        assert_equal "fes2022", client.extremes(station, **window, profile: "observed-best").source
        times = [window.fetch(:start), window.fetch(:start) + 600]
        continuous = client.heights_at(station, times)
        assert_equal "fes2022", continuous.source
        assert_equal client.heights_at(station, times, set_id: "OTC-P-0035/fes2022").items.map(&:height_m), continuous.items.map(&:height_m)
    ensure
        client&.close
    end

    def test_shared_fixture_original_datum_sources_and_stored_routes
        path = File.join(tmpdir, "OTC_20991231.7.json")
        FileUtils.cp(File.join(ROOT, "tests", "noaa-events-datum.json"), path)
        client = OpenTideConstants.new(file: path, mode: :eager)
        station = client.station("OTC-P-0035")
        result = client.datum_sources(station)
        source = station.source_records.first.raw
        retained = result.declarations.select { |declaration| declaration.field_path.start_with?("$[\"source_records\"][0][\"retained_datums\"]") }
        assert_equal 4, retained.length
        assert_equal source.fetch("retained_datums"), retained.map(&:candidate)
        assert retained.all? { |declaration| declaration.scope == "station" && declaration.set_id.nil? && declaration.provenance == source.fetch("provenance") }
        label = result.declarations.find { |declaration| declaration.field_path == "$[\"source_records\"][0][\"original_metadata\"][\"DATUM INFORMATION\"]" }
        assert_equal source.dig("original_metadata", "DATUM INFORMATION"), label.candidate
        assert_equal "unbound", result.prediction_binding.status
        assert_equal ["model_zero_not_bound_to_chart_datum"], result.prediction_binding.limitations
        assert_equal %w[set offset offset], result.alternative_paths.map(&:kind)
        wrapper = result.alternative_paths.last
        assert_equal "OTC-P-0035/stored/alternative", wrapper.offset_id
        assert_equal station.raw.dig("subordinate_offset_alternatives", 0, "offsets", "datum"), wrapper.datum
        assert wrapper.qualifications.all? { |qualification| qualification.keys.sort == %w[field_path value] }
        selected = client.datum_sources(station, set_id: "OTC-P-0035/fes2022")
        assert_empty selected.declarations.select { |declaration| declaration.scope == "offset" }
        assert_equal result.alternative_paths.map(&:to_h), selected.alternative_paths.map(&:to_h)
        assert_raises(FrozenError) { retained.first.candidate["values"]["msl"] = 5 }
    ensure
        client&.close
    end
end
