require_relative "support"

class CurrentRuntimeTest < Minitest::Test
    include TestSupport

    NOTE = "Values must be fetched by the user from CHS IWLS under CHS terms. No CHS predictions or harmonic constants are bundled.".freeze

    def metadata
        { "quantity" => "current", "published_harmonics" => false, "runtime_provider" => "CHS IWLS",
          "runtime_station_id" => "07527", "runtime_provider_station_id" => "63aef09f84e5432cd3b6c509",
          "runtime_status" => "available", "runtime_licence_note" => NOTE }
    end

    def client_with_runtime(mode, id: "OTC-P-0001", values: metadata, source: "chs-current-metadata")
        document = JSON.parse(File.read(fixture("predict", "OTC_20991231.7.json")))
        station_in(document, id)["source_records"] = [
            { "source" => source, "source_record_id" => "source-id", "source_version" => "test",
              "role" => "gauge_station", "disposition" => "licence_restricted", "licence_id" => "noaa",
              "detail" => "Current runtime metadata without bundled current constants.",
              "provenance" => { "input_sha256" => [], "inventory_sha256" => "test" },
              "published_set_ids" => [], "original_metadata" => values }
        ]
        directory = tmpdir
        if mode == :stream
            stations = document.delete("stations")
            path = File.join(directory, "OTC_20991231.7.jsonl")
            File.write(File.join(directory, "OTC_20991231.7.meta.json"), JSON.generate(document))
            File.write(path, stations.map { |station| JSON.generate(station) + "\n" }.join)
        else
            path = File.join(directory, "OTC_20991231.7.json")
            File.write(path, JSON.generate(document))
        end
        OpenTideConstants.new(file: path, mode: mode)
    end

    def current_call(client, operation, id = "OTC-P-0001", **options)
        start = Time.new(2010, 3, 1, 0, 0, 0, "-08:00")
        client.public_send(operation, id, start: start, stop: start + 86_400, **options)
    end

    def test_default_current_error_uses_exact_source_metadata_on_both_entrypoints
        %i[eager stream].each do |mode|
            client = client_with_runtime(mode)
            %i[currents current_events].each do |operation|
                error = assert_raises(OpenTideConstants::NoConstantsError) { current_call(client, operation) }
                assert_equal "no_constants", error.code
                assert_equal "No bundled current constants; runtime_provider=CHS IWLS; runtime_station_id=07527; runtime_provider_station_id=63aef09f84e5432cd3b6c509; runtime_status=available. #{NOTE}", error.message
            end
            error = assert_raises(OpenTideConstants::QuantityMismatchError) { current_call(client, :currents, set_id: "OTC-P-0001/noaa") }
            assert_equal "current requires that quantity", error.message
            assert_raises(OpenTideConstants::InvalidArgumentError) { current_call(client, :currents, bin_number: 0) }
            assert_raises(OpenTideConstants::InvalidArgumentError) { current_call(client, :currents, set_id: "missing") }
            client.close
        ensure
            client&.close
        end
    end

    def test_unresolved_identity_omits_absent_runtime_ids
        values = metadata.reject { |key, _| %w[runtime_station_id runtime_provider_station_id].include?(key) }
        values.merge!("runtime_status" => "identity_unresolved", "historical_current_station_id" => "4375")
        client = client_with_runtime(:stream, id: "OTC-P-0058", values: values, source: "chs-tide-current-tables")
        error = assert_raises(OpenTideConstants::NoConstantsError) { current_call(client, :current_events, "OTC-P-0058") }
        assert_equal "No bundled current constants; runtime_provider=CHS IWLS; historical_current_station_id=4375; runtime_status=identity_unresolved. #{NOTE}", error.message
    ensure
        client&.close
    end

    def test_unrelated_source_or_metadata_keeps_existing_error
        [["unrelated", metadata], ["chs-current-metadata", metadata.merge("quantity" => "water_level")],
         ["chs-current-metadata", metadata.merge("published_harmonics" => true)],
         ["chs-current-metadata", metadata.merge("runtime_provider" => "other")],
         ["chs-current-metadata", metadata.merge("runtime_status" => "unknown")]].each do |source, values|
            client = client_with_runtime(:eager, values: values, source: source)
            error = assert_raises(OpenTideConstants::QuantityMismatchError) { current_call(client, :currents) }
            assert_equal "current requires that quantity", error.message
            client.close
        ensure
            client&.close
        end
    end

    def test_current_model_and_offset_paths_keep_existing_results
        control = OpenTideConstants.new(file: fixture("predict", "OTC_20991231.7.json"), mode: :eager)
        %w[OTC-P-0016 OTC-P-0050].each do |id|
            client = client_with_runtime(:eager, id: id)
            assert_equal Marshal.dump(current_call(control, :current_events, id)), Marshal.dump(current_call(client, :current_events, id))
            if id == "OTC-P-0016"
                assert_equal Marshal.dump(current_call(control, :currents, id)), Marshal.dump(current_call(client, :currents, id))
            else
                assert_raises(OpenTideConstants::ExtremesOnlyError) { current_call(client, :currents, id) }
            end
            client.close
        ensure
            client&.close
        end
    ensure
        control&.close
    end
end
