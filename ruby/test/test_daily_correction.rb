require_relative "support"
require "opentideconstants/canonical"

class DailyCorrectionTest < Minitest::Test
    def daily_sum
        table = OpenTideConstants::AstroTable.new(
            "first_year" => 1969, "last_year" => 1971,
            "constituents" => {"S2" => {"speed_deg_per_hour" => 30.0, "f" => [1.0, 1.0, 1.0], "v0u_deg" => [0.0, 0.0, 0.0]}}
        )
        OpenTideConstants.const_get(:Predict)::Sum.new(table, [{"name" => "S2", "speed_deg_per_hour" => 30.0, "amplitude_m" => 1.0, "phase_deg" => 0.0}], daily: true)
    end

    def test_boundary_event_and_split_window_use_same_native_roots
        sum = daily_sum
        whole = OpenTideConstants.const_get(:Predict).events(sum, -3600, 3600)
        split = OpenTideConstants.const_get(:Predict).events(sum, -3600, 0) + OpenTideConstants.const_get(:Predict).events(sum, 0, 3600)
        assert_equal whole, split
        assert_equal [[0, "high", 1.0]], whole
    end

    def test_per_day_values_remain_independent_of_evaluation_order
        sum = daily_sum
        times = [-86401, -86400, -1, 0, 1, 86400]
        original = times.map { |time| sum.value(time) }
        assert_equal original, times.reverse.map { |time| sum.value(time) }.reverse
        assert_equal original[2], sum.value(-1)
    end

    def test_unknown_daily_name_fails_explicitly
        assert_raises(OpenTideConstants::UnsupportedError) { OpenTideConstants.const_get(:Predict)::DailyCorrection.new(["NOT_A_CONSTITUENT"]) }
    end
    def test_canonical_astronomy_uses_daily_terms_for_selected_model
        predict = OpenTideConstants.const_get(:Predict)
        types = OpenTideConstants.const_get(:CanonicalTypes)
        canonical = OpenTideConstants.const_get(:Canonical).new
        table = OpenTideConstants::AstroTable.new(
            "first_year" => 2025, "last_year" => 2025,
            "constituents" => {"M2" => {"speed_deg_per_hour" => 28.9841042, "f" => [1.0], "v0u_deg" => [0.0]}}
        )
        sum = predict::Sum.new(table, [{"name" => "M2", "speed_deg_per_hour" => 28.9841042, "amplitude_m" => 1.0, "phase_deg" => 0.0}], daily: true)
        context = predict::Context.new(total: sum)
        model = types::PredictionModel.new(station: nil, release_view: nil, constant_set: nil, convention: nil,
            astro_table: nil, required_constituents: nil, reference_bin: nil, mean_term: 0.0, datum_source: nil,
            native_context: context, selection_context: context, prepared_datum: "mean_level")
        [Time.utc(2025, 1, 1).to_i, Time.utc(2025, 7, 1).to_i].each do |instant|
            terms = canonical.__send__(:evaluate_astronomy, selected_prediction_model: model, utc_instant: instant)
            elapsed = (instant - terms.epoch_hours * 3600.0) / 3600.0
            result = terms.constituent_terms.sum do |speed, amplitude, argument, _omega|
                amplitude * Math.cos(predict.angle(speed * elapsed + argument) * predict::RAD)
            end
            assert_in_delta sum.value(instant), result, 1e-12
        end
    end
end
