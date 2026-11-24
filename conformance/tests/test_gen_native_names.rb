require "json"
require "minitest/autorun"

GENERATOR = File.expand_path("../tools/gen_native_names.rb", __dir__)
require GENERATOR if File.file?(GENERATOR)

class NativeNamesTest < Minitest::Test
    def setup
        assert File.file?(GENERATOR), "the real native-name generator is missing"
        @source = JSON.parse(File.read(File.expand_path("../api.json", __dir__)))
        @generator = NativeNames.new(@source)
        @generated = @generator.generate
    end

    def member(owner, name)
        @generated.fetch("objects").fetch(owner).fetch("members").find { |row| row["name"] == name }
    end

    def test_generates_shared_names_and_execution_modifiers
        assert_equal "stationByAlias", member("Release", "station_by_alias")["kotlin"]
        assert_equal true, member("Client", "open")["kotlin_suspend"]
        assert_equal false, member("Release", "heights")["kotlin_suspend"]
        assert_equal "Iterator<Station>", member("Release", "iter_stations")["kotlin_type"]
    end

    def test_generates_types_defaults_and_missing_swift_filters
        cache = member("Client", "open").fetch("args").find { |row| row["name"] == "cache_dir" }
        assert_equal ["cacheDir", "String?", "null"], cache.values_at("kotlin", "kotlin_type", "kotlin_default")
        filter = @generated.fetch("filters").find { |row| row["name"] == "source_type" }
        assert_equal ["sourceType", "String?", "nil", "sourceType", "String?", "null"],
            filter.values_at("swift", "swift_type", "swift_default", "kotlin", "kotlin_type", "kotlin_default")
    end

    def test_generates_error_and_enum_names_without_changing_raw_values
        assert_equal "NetworkException", @generated.fetch("errors").find { |row| row["code"] == "network" }["kotlin"]
        assert_nil @generated.fetch("errors").find { |row| row["code"] == "not_found" }["kotlin"]
        assert_equal "FALLBACK_TIME_BASE_DISPUTED", @generated.dig("naming", "kotlin_enums", "qc_flag", "values", "fallback:time_base_disputed")
        assert_equal @source["enums"], @generated["enums"]
    end

    def test_generation_is_idempotent_and_preserves_behavior_source
        assert_equal @generated, NativeNames.new(@generated).generate
        assert_equal @source["after_close"], @generated["after_close"]
        assert_equal @source["environment"], @generated["environment"]
    end

    def test_keeps_native_applicability_and_local_datetime_contract
        assert_equal "open", member("Client", "open")["swift"]
        assert_equal "ZonedDateTime?", member("HeightPoint", "local_datetime")["kotlin_type"]
        assert_nil member("HeightPoint", "local_time_object")["kotlin"]
        refute member("HeightPoint", "local_time_object").key?("swift")
    end

    def test_stale_and_extra_generated_mappings_are_detected
        @generated["objects"]["Release"]["members"][0]["kotlin"] = "staleMapping"
        @generated["naming"]["kotlin_enums"]["phantom"] = {}
        refute_empty NativeNames.new(@generated).differences
        @generated["filters"][0]["kotlin_hand_set"] = "unexpected"
        assert_raises(ArgumentError) { NativeNames.new(@generated).generate }
    end

    def test_missing_null_columns_and_extra_modifier_are_rejected
        member("Release", "station_by_alias").delete("kotlin_default")
        assert_includes NativeNames.new(@generated).differences.join("\n"), "kotlin_default"
        member("Station", "type")["kotlin_suspend"] = true
        assert_raises(ArgumentError) { NativeNames.new(@generated).generate }
    end

    def test_error_swift_names_and_extra_error_columns_are_checked
        @generated.fetch("errors")[1]["swift"] = "handWrittenError"
        refute_empty NativeNames.new(@generated).differences
        @generated.fetch("errors")[1]["kotlin_extra"] = "unexpected"
        assert_raises(ArgumentError) { NativeNames.new(@generated).generate }
    end

    def test_readme_table_uses_complete_generated_names
        table = @generator.readme_table
        assert_includes table, "| Release.station_by_alias | stationByAlias |"
        assert_includes table, "| errors.network | NetworkException |"
        assert_includes table, "| enums.qc_flag.fallback:time_base_disputed | FALLBACK_TIME_BASE_DISPUTED |"
    end

    %w[buffer_too_small out_of_memory not_built].each do |code|
        define_method("test_readme_marks_c_only_#{code}_as_not_applicable") do
            row = @source.fetch("errors").find { |error| error.fetch("code") == code }
            assert_equal ["c"], row.fetch("languages")
            assert_nil row.fetch("kotlin")
            line = @generator.readme_table.lines.find { |entry| entry.start_with?("| errors.#{code} |") }
            assert_equal "| errors.#{code} | (not applicable) |\n", line
        end
    end

    def test_readme_keeps_not_found_as_a_null_return
        line = @generator.readme_table.lines.find { |entry| entry.start_with?("| errors.not_found |") }
        assert_equal "| errors.not_found | (returns null) |\n", line
    end

    def test_decided_android_cache_metadata_preserves_shared_precedence
        cache = @source.fetch("objects").fetch("Client").fetch("members").find { |row| row["name"] == "open" }.fetch("args").find { |row| row["name"] == "cache_dir" }
        defaults = cache["platform_defaults"]
        refute_nil defaults, "shared cache_dir platform metadata is missing"
        assert_equal({ "property" => "java.vm.name", "equals" => "Dalvik" }, defaults.dig("android", "predicate"))
        assert_equal "${java.io.tmpdir}/opentideconstants/v1", defaults.dig("android", "default")
        assert_equal ["explicit cache_dir", "OPENTIDECONSTANTS_CACHE_DIR", "platform cache directory"], defaults.fetch("precedence")
        assert_equal "common desktop platform cache directory", defaults.dig("desktop_jvm", "default")
    end

    def test_b02_projection_retains_original_shape_and_cites_exact_shared_row
        path = File.expand_path("../canonical/native-shape.json", __dir__)
        assert File.file?(path), "accepted B02 projection is missing"
        shape = JSON.parse(File.read(path))
        concept = shape.fetch("concepts").find { |row| row["name"] == "platform_defaults" }
        assert_equal({ "type_ref" => "EffectiveOptions", "nullable" => false }, concept.fetch("shape"))
        assert_equal "all canonical_contract.args", shape.dig("type_definitions", "EffectiveOptions", "arguments")
        assert_equal "api.json#/objects/Client/members/0/args/2", concept.fetch("platform_default_contract").fetch("api_ref")
    end

    def platform_documents
        canonical = File.expand_path("../canonical", __dir__)
        path = File.join(canonical, "platform-default-cases.json")
        assert File.file?(path), "generated shared platform-default vectors are missing"
        [JSON.parse(File.read(File.join(canonical, "native-shape.json"))), JSON.parse(File.read(path))]
    end

    def test_consumes_all_four_generated_shared_platform_vectors
        shape, document = platform_documents
        assert_empty @generator.platform_default_problems(shape, document)
        assert_equal 4, document.fetch("cases").length
        assert_equal [false, true, true, true], document.fetch("cases").map { |row| row.dig("expected", "android") }
    end

    def test_rejects_contradictory_expectations_for_each_shared_vector
        shape, document = platform_documents
        document.fetch("cases").each_with_index do |row, index|
            changed = Marshal.load(Marshal.dump(document))
            changed["cases"][index]["expected"]["cache_dir"] = "/wrong-cache"
            assert_includes @generator.platform_default_problems(shape, changed).join("\n"), "#{row.fetch('id')}.expected.cache_dir"
        end
    end

    def test_rejects_missing_extra_and_duplicate_vectors
        shape, document = platform_documents
        [[], document.fetch("cases").drop(1), document.fetch("cases") + [document.fetch("cases").first],
            [document.fetch("cases").first] * 4].each do |rows|
            changed = document.merge("cases" => rows)
            refute_empty @generator.platform_default_problems(shape, changed)
        end
    end

    def test_rejects_unresolved_or_inconsistent_b02_links
        shape, document = platform_documents
        changed = document.merge("api_ref" => "api.json#/missing")
        assert_includes @generator.platform_default_problems(shape, changed).join("\n"), "api_ref"
        shape.fetch("concepts").first.fetch("platform_default_contract")["row_id"] = "wrong-row"
        assert_includes @generator.platform_default_problems(shape, document).join("\n"), "B02"
    end

    def test_rejects_a_self_consistent_redefinition_of_the_approved_android_rule
        shape, document = platform_documents
        changed_source = Marshal.load(Marshal.dump(@source))
        changed_source["objects"]["Client"]["members"][0]["args"][2]["platform_defaults"]["android"]["predicate"]["equals"] = "ART"
        assert_includes NativeNames.new(changed_source).platform_default_problems(shape, document).join("\n"), "approved Android predicate"
    end

end
