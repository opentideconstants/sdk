require_relative "support"
require "opentideconstants/canonical"

class ModelMetadataTest < Minitest::Test
    def test_source_record_detail_is_frozen_when_omitted_or_provided
        [{}, {"detail" => "Original source detail"}].each do |fields|
            raw = fields.merge("published_set_ids" => [])
            record = OpenTideConstants::SourceRecord.new(raw, licences: {})
            expected = fields.fetch("detail", "")
            assert_equal expected, record.detail
            assert_predicate record.detail, :frozen?
            assert_raises(FrozenError) { record.detail << "changed" }
            assert_equal expected, record.detail
            assert_same raw, record.raw
            assert_same raw["detail"], record.detail if fields.key?("detail")
            assert_equal fields.key?("detail"), record.raw.key?("detail")
        end
    end

    def test_projection_preserves_profile_and_source_for_each_result_type
        types = OpenTideConstants.const_get(:CanonicalTypes)
        canonical = OpenTideConstants.const_get(:Canonical).new
        raw = {"requested_profile" => "official", "resolved_profile" => "official", "selection_status" => "measured",
               "selection_evidence" => "evidence", "source" => "agency"}
        %w[HeightSeries ExtremeList CurrentSeries CurrentEventList].each do |name|
            native = OpenTideConstants.const_get(name).new(**raw.to_h { |key, value| [key.to_sym, value] })
            contract = types::FieldContracts.new(model_type: name, fields: [], native_context: native)
            result = canonical.__send__(:materialize_typed_model, raw_fields: raw, field_contract: contract, origin: nil, model_type: name)
            raw.each { |field, value| assert_equal value, result.public_send(field), "#{name}.#{field}" }
        end
    end
end
