require "digest"

class OpenTideConstants
    # Internal fingerprint of the source-bound, fixed historical fields.
    module HistoricalFingerprint
        DOMAIN = "OTC-HISTORICAL-FIXED-V1\0".b.freeze
        ANCHORS = {
            "noaa-2020-atlantic-table2-2513" => "b1e50c3627bc23655796779d408e5e6a64118ad067c8a1b7aaf3bac4aadcd160",
            "noaa-2020-pacific-table2-517" => "d852f7cc264fd813be51c05fabf7d1981b2db4965a3648da94c0a2dedc5ec185"
        }.freeze
        TOP = %w[offset_id source source_type source_version source_record_id qc_status reference_station_id height_adjusted_type time_offset_high_min time_offset_low_min height_offset_high height_offset_low datum].freeze
        VINTAGE = %w[publication_year source_lifecycle current_validity current_accuracy removal_events].freeze
        PROVENANCE = %w[source_manifest_sha256 book annual_table_row printed_page pdf_page raw_row_text].freeze

        def self.encode(value)
            case value
            when nil then "Z".b
            when true then "T".b
            when false then "F".b
            when Numeric
                number = value.to_f
                raise ArgumentError, "nonfinite number" unless number.finite?
                "N".b + [number.zero? ? 0.0 : number].pack("G")
            when String
                text = value.encode(Encoding::UTF_8)
                raise ArgumentError, "invalid UTF-8" unless text.valid_encoding? && text.bytesize <= 0xffff_ffff
                "S".b + [text.bytesize].pack("N") + text.b
            when Array
                raise ArgumentError, "array too long" if value.length > 0xffff_ffff
                "A".b + [value.length].pack("N") + value.map { |item| encode(item) }.join.b
            when Hash
                raise ArgumentError, "invalid keys" unless value.length <= 0xffff_ffff && value.keys.all? { |key| key.is_a?(String) }
                keys = value.keys.sort_by { |key| key.encode(Encoding::UTF_8).b }
                "O".b + [keys.length].pack("N") + keys.map { |key| encode(key) + encode(value.fetch(key)) }.join.b
            else
                raise ArgumentError, "not JSON"
            end
        end

        def self.matches?(data)
            anchor = ANCHORS[data.fetch("offset_id")]
            return false unless anchor
            vintage = data.fetch("vintage")
            provenance = data.fetch("provenance")
            projected = TOP.to_h { |key| [key, data.fetch(key)] }
            projected["vintage"] = VINTAGE.to_h { |key| [key, vintage.fetch(key)] }
            projected["provenance"] = PROVENANCE.to_h { |key| [key, provenance.fetch(key)] }
            { "id_crosswalk" => %w[legacy_id status modern_alias_verified],
              "reference_binding" => %w[noaa_id station_id mapping_status] }.each do |key, fields|
                projected["provenance"][key] = fields.to_h { |field| [field, provenance.fetch(key).fetch(field)] }
            end
            Digest::SHA256.hexdigest(DOMAIN + encode(projected)) == anchor
        rescue KeyError, TypeError, ArgumentError, RangeError, EncodingError, NoMethodError
            false
        end
    end
    private_constant :HistoricalFingerprint
end
