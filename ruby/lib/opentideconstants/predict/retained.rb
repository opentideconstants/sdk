require "date"
require "digest"
require "json"

class OpenTideConstants
    module Predict
        module_function

        def binding_json(value)
            case value
            when Hash
                "{" + value.keys.sort.map { |key| JSON.generate(key) + ":" + binding_json(value[key]) }.join(",") + "}"
            when Array
                "[" + value.map { |item| binding_json(item) }.join(",") + "]"
            when Float
                # Source binding uses Python JSON, independently of encode_cache_json cache JSON.
                raise JSON::GeneratorError, "nonfinite binding number" unless value.finite?
                text = value.to_s
                if text.include?("e")
                    coefficient, exponent = text.split("e")
                    power = exponent.to_i
                    if power >= -4 && power < 16
                        text = format("%.#{[0, coefficient.delete("-.").length - 1 - power].max}f", value)
                        text += ".0" unless text.include?(".")
                    else
                        coefficient = coefficient.delete_suffix(".0")
                        text = coefficient + "e" + (power < 0 ? "-" : "+") + power.abs.to_s.rjust(2, "0")
                    end
                end
                text
            else
                JSON.generate(value)
            end
        end

        def binding_digest(value)
            Digest::SHA256.hexdigest(binding_json(value))
        end

        def finite_height?(value)
            (value.is_a?(Integer) || value.is_a?(Float)) && value.finite?
        end

        def binding_hash?(value)
            value.is_a?(String) && value.match?(/\A[0-9a-f]{64}\z/)
        end

        def own_source?(source, model)
            aliases = {"ticon" => "ticon-4", "gesla" => "gesla-fit"}
            aliases.fetch(source["source"], source["source"]) == model["source"] &&
                %w[source_record_id source_version source_model].all? { |key| source[key] == model[key] }
        end

        def published_own_source?(source, model)
            own_source?(source, model) && Array(source["published_set_ids"]).include?(model["set_id"])
        end

        def response_object(response)
            JSON.parse(response)
        rescue JSON::ParserError, TypeError
            nil
        end

        def published_model_anchor(station, constants, table, fields, epoch)
            model = constants.raw
            digest = binding_digest(model)
            begin
                years = epoch.split("-").map { |year| Integer(year) }
                return nil unless years.length == 2
                first, last = years
                start = Time.utc(first, 1, 1).to_f
                stop = Time.utc(last + 1, 1, 1).to_f
            rescue ArgumentError, TypeError, NoMethodError
                return nil
            end
            %w[MTL MHW MLW MHHW MLLW].each do |key|
                published, field = table[key], fields[key] || {}
                next unless finite_height?(published) && field["name"] == key && field["value"] == published
                method = %w[MHHW MLLW].include?(key) ? "sdk_harmonic_extremes_monthly_tidal_day_means_v1" : "sdk_harmonic_extremes_event_means_v1"
                candidates = []
                Array(station.raw["source_records"]).each do |source|
                    next unless published_own_source?(source, model)
                    Array(source["retained_datums"]).each do |candidate|
                        binding, window = candidate["input_binding"] || {}, candidate["window"] || {}
                        value = (candidate["values"] || {})[key.downcase]
                        next unless candidate["kind"] == "computed" && candidate["method"] == method && candidate["units"] == "m" &&
                            Array((candidate["reliability"] || {})["limitations"]).include?("published_anchor_alignment_only") &&
                            (candidate["frame"] || {})["kind"] == "harmonic_mean" &&
                            candidate["source_record_id"] == source["source_record_id"] && candidate["set_id"] == model["set_id"] &&
                            binding["set_id"] == model["set_id"] && binding["constant_set_sha256"] == digest && binding["algorithm"] == "otc-predict-1" &&
                            binding["convention_id"] == model["convention_id"] && binding["astro_table_id"] == constants.convention.raw["astro_table_id"] &&
                            %w[request_sha256 results_sha256 native_sha256 binary_sha256].all? { |name| binding_hash?(binding[name]) } && finite_height?(value)
                        begin
                            first_value, last_value = window.fetch("start"), window.fetch("end")
                            next if Date._iso8601(first_value)[:offset].nil? || Date._iso8601(last_value)[:offset].nil?
                            next unless Time.iso8601(first_value).to_i == start && Time.iso8601(last_value).to_i == stop
                        rescue ArgumentError, TypeError, KeyError
                            next
                        end
                        candidates << [value, candidate]
                    end
                end
                next if candidates.empty?
                return nil unless candidates.all? { |value, _| value == candidates.first[0] }
                return [key, candidates.first[0], candidates.first[1]]
            end
            nil
        end

        def published_msl_datums(station, constants, raw)
            return raw unless constants && constants.quantity == :water_level
            named, basis = (raw["named"] || {}).dup, (raw["basis"] || {}).dup
            additions, superseded_additions = {}, {}
            endpoint = "https://api.tidesandcurrents.noaa.gov/mdapi/prod/webapi/stations/"
            height_keys = %w[stnd navd88 vivd09 msl mhhw mhw mtl dtl mlw mllw hat lat mhwn mlwn mhws mlws]
            Array(station.raw["source_records"]).each do |source|
                ident = source["source_record_id"]
                next unless source["source"] == "noaa" && ident.is_a?(String) && ident.match?(/\A[[:digit:]]+\z/)
                metadata = source["original_metadata"] || {}
                Array(source["retained_datums"]).each do |candidate|
                    binding, frame, proof = candidate["input_binding"] || {}, candidate["frame"] || {}, candidate["basis"] || {}
                    epoch, digest = proof["epoch"], binding["sha256"]
                    resource = binding["source_url"] == endpoint + ident + "/supersededdatums.json?units=metric" ? "supersededdatums" : "datums"
                    superseded = resource == "supersededdatums"
                    next unless candidate["kind"] == "published" && candidate["units"] == "m" && candidate["source_record_id"] == ident &&
                        frame["kind"] == "gauge_zero" && frame["name"] == "STND" && frame["tie_status"] == "source_declared" &&
                        epoch.is_a?(String) && !epoch.empty? && binding_hash?(digest) &&
                        binding["source_url"] == endpoint + ident + "/" + resource + ".json?units=metric"
                    source_metadata = proof["source_metadata"] || {}
                    next if superseded && !(proof["historical"] == true && binding["source_resource"] == resource && binding["identity_station_id"] == ident &&
                        source_metadata["self"] == endpoint + ident + "/supersededdatums.json" && source_metadata["units"] == "meters" && source_metadata["epoch"] == epoch)
                    values, fields = candidate["values"] || {}, proof["source_fields"] || {}
                    table, response = values, metadata[resource + "_response_json"]
                    next if response.nil? && !binding_hash?(binding["receipt_sha256"])
                    unless response.nil?
                        next unless response.is_a?(String) && Digest::SHA256.hexdigest(response) == digest && metadata[resource + "_response_sha256"] == digest
                        body = response_object(response)
                        next unless body.is_a?(Hash) && body["self"] == endpoint + ident + "/" + resource + ".json" && body["units"] == "meters" && body["epoch"] == epoch
                        table = Array(body["datums"]).select { |row| row.is_a?(Hash) }.to_h { |row| [row["name"], row["value"]] }
                    end
                    msl, anchor = table["MSL"], nil
                    if msl.nil?
                        anchor = published_model_anchor(station, constants, table, fields, epoch)
                        next unless anchor
                        msl = table[anchor[0]]
                    elsif !finite_height?(msl) || response.nil? && (fields["MSL"] || {})["value"] != msl
                        next
                    end
                    next unless msl.is_a?(Integer) || msl.is_a?(Float)
                    identity = response_object(metadata["identity_binding_json"] || "{}")
                    next unless identity
                    model = constants.raw
                    same_gauge = model["source"] == "noaa" && model["source_record_id"] == ident
                    original = identity["original_inventory_source_tuple"] || {}
                    same_gauge ||= identity["same_gauge_asserted"] == true && original["source"] == "gesla" && model["source"] == "gesla-fit" &&
                        %w[source_record_id source_version].all? { |key| original[key] == model[key] }
                    flags = [superseded || !same_gauge ? "low" : "medium", "bound via published MSL; assumes model mean = agency MSL (epoch #{epoch})"]
                    if anchor
                        key, _, computed = anchor
                        proof_binding = computed["input_binding"]
                        flags = ["low", "aligned via published #{key} (#{epoch}); model-computed #{key} matched",
                                 "assumes published and modeled tidal anchors coincide; no surveyed tie or accuracy asserted",
                                 "never default; explicit named datum only",
                                 "model anchor set #{model['set_id']}; model SHA256 #{proof_binding['constant_set_sha256']}",
                                 "model anchor request SHA256 #{proof_binding['request_sha256']}; results SHA256 #{proof_binding['results_sha256']}"]
                    end
                    flags.concat(["superseded NOAA epoch#{epoch.tr('-', '–')}, published", "no current-epoch or current-profile tie is asserted", "never default; explicit named datum only"]) if superseded
                    flags << "different-model binding; no same-gauge or surveyed frame tie asserted" unless same_gauge
                    model_epoch = ((raw["basis"] || {})["msl"] || {})["epoch"]
                    flags << "model and agency MSL epochs differ or model epoch is unknown" if anchor.nil? && model_epoch != epoch
                    mean_in_zero = raw["zero"] == "harmonic_mean" ? 0.0 : raw["msl_offset_m"]
                    values.each do |key, value|
                        name, field = key.downcase, fields[key] || {}
                        next if superseded && name != "stnd"
                        next if anchor && !%w[stnd navd88].include?(name)
                        next unless height_keys.include?(name) && !named.key?(name) && finite_height?(value) && field["name"] == key && field["value"] == value && table[key] == value
                        level = value - msl + (anchor ? anchor[1] : 0.0) + (mean_in_zero || 0.0)
                        target = superseded ? superseded_additions : additions
                        entry = {"kind" => "published", "method" => anchor ? "published_anchor_binding" : "published_msl_binding", "source_name" => "NOAA " + ident,
                                 "epoch" => epoch, "uncertainty_m" => nil, "flags" => flags, "_retained" => true, "_retained_mean" => mean_in_zero.nil?}
                        entry["data_span"] = anchor[2]["window"] if anchor
                        (target[name] ||= []) << [level, entry]
                    end
                end
            end
            additions.each do |key, candidates|
                msl_candidates = candidates.select { |item| item[1]["method"] == "published_msl_binding" }
                candidates = msl_candidates unless msl_candidates.empty?
                named[key], basis[key] = candidates.first if candidates.length == 1
            end
            if !named.key?("stnd") && Array(additions["stnd"]).empty?
                candidates = superseded_additions["stnd"] || []
                msl_candidates = candidates.select { |item| item[1]["method"] == "published_msl_binding" }
                candidates = msl_candidates unless msl_candidates.empty?
                named["stnd"], basis["stnd"] = candidates.first if candidates.length == 1
            end
            raw.merge("named" => named, "basis" => basis)
        end

        def observed_datum_candidates(station, constants)
            additions = {}
            return additions unless constants
            model = constants.raw
            datum, provenance = model["datum"] || {}, model["provenance"] || {}
            zero = datum["msl_offset_m"]
            return additions unless model["source"] == "gesla-fit" && model["quantity"] == "water_level" && finite_height?(zero) &&
                model["time_base"].is_a?(Hash) && model["time_base"]["published"]
            convention = constants.convention.raw
            return additions unless convention["phase_reference"] == "greenwich_utc" && convention["v0_model"] == "schureman_tcd" && convention["nodal_handling"] == "f_u_at_prediction"
            model_sha = binding_digest(model)
            fields = %w[constant_set_sha256 model_tcd_sha256 source_candidate_sha256]
            Array(station.raw["source_records"]).each do |source|
                next unless source["source"] == "gesla" && published_own_source?(source, model)
                Array(source["retained_datums"]).each do |candidate|
                    proof, frame = candidate["input_binding"] || {}, candidate["frame"] || {}
                    next unless proof.is_a?(Hash) && frame.is_a?(Hash)
                    next unless candidate["kind"] == "observed" && candidate["method"] == "first_reduction" && candidate["units"] == "m" && frame["kind"] == "gauge_zero" &&
                        candidate["set_id"] == model["set_id"] && candidate["source_record_id"] == source["source_record_id"] && candidate["uncertainty_m"].nil? &&
                        (fields + %w[fit_sha256 tcd_sha256 member_sha256]).all? { |key| proof[key].is_a?(String) && proof[key].length == 64 } && proof["constant_set_sha256"] == model_sha
                    next unless proof["station_id"] == station.station_id && proof["set_id"] == model["set_id"] && proof["source_record_id"] == source["source_record_id"] &&
                        Array(provenance["input_sha256"]).include?(proof["member_sha256"]) && proof["model_tcd_sha256"] == provenance["tcd_sha256"] &&
                        proof["model_tcd_sha256"] == convention["tables_sha256"] && proof["time_base"] == model["time_base"] && proof["fit_segment"] == model["fit_segment"]
                    original_zero = proof["original_zero"] || {}
                    next unless original_zero.is_a?(Hash) && %w[zero zero_name msl_offset_m].all? { |key| original_zero.key?(key) && original_zero[key] == datum[key] }
                    original = candidate.merge("input_binding" => proof.reject { |key, _| fields.include?(key) })
                    next unless binding_digest(original) == proof["source_candidate_sha256"] && Array(source["retained_datums"]).include?(original)
                    window, candidate_basis = candidate["window"] || {}, candidate["basis"] || {}
                    months = candidate_basis.is_a?(Hash) ? candidate_basis["counted_months"] || [] : []
                    begin
                        next unless !months.empty? && months == months.uniq.sort
                        first, last = [months.first, months.last].map { |month| Date.iso8601(month + "-01") }
                        next unless Date.iso8601(window.fetch("start")) == first && Date.iso8601(window.fetch("end")) == Date.new(last.year, last.month, -1)
                    rescue KeyError, TypeError, ArgumentError
                        next
                    end
                    reliability = candidate["reliability"] || {}
                    flags = Array(reliability["limitations"]) + ["observed gauge_zero converted using authenticated own-model zero; no surveyed tie asserted", "observed window #{window['start']} to #{window['end']}"]
                    local = candidate.merge("_observed_bound" => true, "reliability" => reliability.merge("limitations" => flags))
                    (candidate["values"] || {}).each { |key, value| (additions[key] ||= []) << [value, local] if finite_height?(value) }
                end
            end
            additions
        end

        def ticon_msl_datums(station, constants, raw)
            return raw unless constants && constants.source == "ticon-4" && constants.quantity == :water_level
            model = constants.raw
            return raw unless (model["datum"] || {})["msl_offset_m"].nil? && model["time_base"].is_a?(Hash) && model["time_base"]["published"]
            named, basis, additions = (raw["named"] || {}).dup, (raw["basis"] || {}).dup, {}
            label = "assumes model mean = observed MSL (TICON same-frame), not an exact tie"
            Array(station.raw["source_records"]).each do |source|
                next unless source["source"] == "ticon" && published_own_source?(source, model)
                Array(source["retained_datums"]).each do |candidate|
                    proof, frame = candidate["input_binding"] || {}, candidate["frame"] || {}
                    original_zero = proof["original_zero"] || {}
                    next unless candidate["kind"] == "observed" && candidate["method"] == "first_reduction" && candidate["units"] == "m" && frame["kind"] == "gauge_zero" &&
                        candidate["set_id"] == model["set_id"] && candidate["source_record_id"] == source["source_record_id"] && candidate["uncertainty_m"].nil? &&
                        proof["station_id"] == station.station_id && proof["set_id"] == model["set_id"] && proof["source_record_id"] == source["source_record_id"] &&
                        proof["time_base"] == model["time_base"] && proof["fit_segment"] == model["fit_segment"] &&
                        %w[zero zero_name msl_offset_m].all? { |key| original_zero.key?(key) && original_zero[key].nil? } &&
                        %w[member_sha256 fit_sha256].all? { |key| binding_hash?(proof[key]) }
                    values = candidate["values"] || {}
                    msl = values["msl"]
                    next unless finite_height?(msl)
                    flags = ["low", label, "never default; explicit named datum only"] + Array((candidate["reliability"] || {})["limitations"])
                    %w[mhhw mllw].each do |key|
                        value = values[key]
                        next if named.key?(key) || !finite_height?(value)
                        (additions[key] ||= []) << [value - msl, {"kind" => "observed", "method" => "ticon_observed_msl_binding", "source_name" => "TICON " + source["source_record_id"],
                            "data_span" => candidate["window"], "uncertainty_m" => nil, "flags" => flags, "_retained" => true, "_retained_mean" => true}]
                    end
                end
            end
            additions.each { |key, candidates| named[key], basis[key] = candidates.first if candidates.length == 1 }
            raw.merge("named" => named, "basis" => basis)
        end

        def chs_mwl_datums(release, station, constants, raw)
            return raw unless constants && constants.quantity == :water_level && !(raw["named"] || {}).key?("llwlt")
            label = "bound via CHS MWL; assumes model mean = CHS MWL; frame/epoch undeclared by CHS"
            type_ids = {"mwl" => "5cec2eba3d0f4a04cc64d5d2", "llwlt" => "5cec2eba3d0f4a04cc64d5d3"}
            bridges = []
            Array(station.raw["source_records"]).each do |source|
                ident = source["source_record_id"]
                next unless source["source"] == "chs-iwls" && ident.is_a?(String) && !ident.empty?
                licence = release.licence(source["licence_id"])
                next if release.instance_variable_get(:@commercial_only) && (!licence || licence.commercial_use != true)
                metadata = source["original_metadata"] || {}
                response, digest = metadata["metadata_response_json"], metadata["metadata_response_sha256"]
                url = "https://api-iwls.dfo-mpo.gc.ca/api/v1/stations/" + ident + "/metadata"
                inputs = Array((source["provenance"] || {})["input_sha256"])
                next unless response.is_a?(String) && Digest::SHA256.hexdigest(response) == digest && inputs.include?(digest) && metadata["metadata_response_url"] == url
                body = response_object(response)
                next unless body.is_a?(Hash) && body["id"] == ident && body["code"] == metadata["station_code"] && body["heights"].is_a?(Array)
                pair = type_ids.to_h { |key, _| [key, []] }
                Array(source["retained_datums"]).each do |candidate|
                    proof, basis = candidate["input_binding"] || {}, candidate["basis"] || {}
                    source_response = proof["source_response"] || {}
                    registry, units = proof["height_type_registry"] || {}, proof["unit_registry"] || {}
                    height_type, phenomenon = registry["height_type"] || {}, units["phenomenon"] || {}
                    frame, row_index = candidate["frame"] || {}, source_response["source_row_index"]
                    next unless candidate["kind"] == "published" && candidate["units"] == "m" && candidate["source_record_id"] == ident && candidate["uncertainty_m"].nil? &&
                        frame["kind"] == "unknown" && frame["tie_status"] == "unknown" && basis["epoch"].nil? && basis["reference"].nil? && basis["source_licence_id"] == source["licence_id"] &&
                        source_response["sha256"] == digest && source_response["source_url"] == url && source_response["source_field"] == "heights" &&
                        row_index.is_a?(Integer) && row_index >= 0 && row_index < body["heights"].length && inputs.include?(registry["sha256"]) && inputs.include?(units["sha256"]) &&
                        phenomenon["unit"] == "m" && phenomenon["code"] == "wl" && height_type["phenomenonId"] == phenomenon["id"]
                    row = body["heights"][row_index]
                    next unless row.is_a?(Hash) && row == basis["source_fields"]
                    type_ids.each do |key, type_id|
                        value = (candidate["values"] || {})[key]
                        next unless basis["source_name"] == key.upcase && height_type["code"] == key.upcase && height_type["id"] == type_id && row["heightTypeId"] == type_id &&
                            finite_height?(value) && (row["value"].is_a?(Integer) || row["value"].is_a?(Float)) && value == row["value"]
                        pair[key] << [value, candidate]
                    end
                end
                next unless pair.values.all? { |candidates| candidates.length == 1 }
                mwl, mwl_candidate = pair["mwl"].first
                target, target_candidate = pair["llwlt"].first
                next unless mwl_candidate["frame"] == target_candidate["frame"]
                flags = ["low", label, "never default; explicit named datum only"]
                [mwl_candidate, target_candidate].each do |candidate|
                    flags.concat(Array((candidate["reliability"] || {})["limitations"]))
                    rights = (candidate["basis"] || {})["rights_limitation"]
                    flags << rights if rights.is_a?(String) && !rights.empty?
                    flags << "CHS source " + ident + "; candidate SHA256 " + binding_digest(candidate)
                end
                mean_in_zero = raw["zero"] == "harmonic_mean" ? 0.0 : raw["msl_offset_m"]
                bridges << [target - mwl + (mean_in_zero || 0.0), {"kind" => "published", "method" => "chs_mwl_binding", "source_name" => "CHS " + body["code"],
                    "epoch" => nil, "uncertainty_m" => nil, "flags" => flags.reject { |flag| flag.nil? || flag == false || flag == "" }.uniq,
                    "_retained" => true, "_retained_mean" => mean_in_zero.nil?}]
            end
            return raw unless bridges.length == 1
            value, provenance = bridges.first
            raw.merge("named" => (raw["named"] || {}).merge("llwlt" => value), "basis" => (raw["basis"] || {}).merge("llwlt" => provenance))
        end

        def own_series_stnd(station, constants, raw)
            zero = raw["msl_offset_m"]
            return raw unless constants && constants.source == "gesla-fit" && constants.quantity == :water_level && !(raw["named"] || {}).key?("stnd") &&
                [nil, "gauge_zero"].include?(raw["zero"]) && [nil, "Station Datum"].include?(raw["zero_name"]) && finite_height?(zero)
            model = constants.raw
            labels = ["Station Datum", "USGS Station Datum (see station page for tie to geocentric datum)"]
            matches = []
            Array(station.raw["source_records"]).each do |source|
                next unless source["source"] == "gesla" && published_own_source?(source, model)
                metadata = source["original_metadata"] || {}
                label, member = metadata["DATUM INFORMATION"], metadata["original_member_sha256"]
                next unless labels.include?(label) && metadata["FILE NAME"] == model["source_record_id"] && binding_hash?(member) && Array((model["provenance"] || {})["input_sha256"]).include?(member)
                header = response_object(metadata["original_row_json"] || "{}")
                next unless header.is_a?(Hash) && header["DATUM INFORMATION"] == label && header["FILE NAME"] == model["source_record_id"]
                flags = ["OWN-SERIES " + label + "; authenticated GESLA series origin", "NOAA STND or surveyed-plane equivalence is not established",
                         "uncertainty unproved; no numeric uncertainty asserted", "never default; explicit named datum only", "own series member SHA256 " + member]
                flags << "geocentric tie is not established; source wording retained without inferring a transform" if label == labels[1]
                matches << {"kind" => "published", "method" => "own_series_station_datum", "source_name" => "GESLA own series " + source["source_record_id"],
                    "epoch" => nil, "uncertainty_m" => nil, "_retained" => true, "_retained_mean" => false, "flags" => flags}
            end
            return raw unless matches.length == 1
            raw.merge("named" => (raw["named"] || {}).merge("stnd" => 0.0), "basis" => (raw["basis"] || {}).merge("stnd" => matches.first))
        end

        def retained_datum(release, station, constants = nil, offsets: nil)
            model = constants ? constants.raw : {}
            raw = (offsets || model)["datum"] || {}
            named, basis, additions = (raw["named"] || {}).dup, (raw["basis"] || {}).dup, {}
            Array(station.raw["source_records"]).each do |source|
                Array(source["retained_datums"]).each do |candidate|
                    next unless candidate["kind"] == "computed" && candidate["units"] == "m"
                    next if Array((candidate["reliability"] || {})["limitations"]).include?("published_anchor_alignment_only")
                    next unless candidate["source_record_id"] == source["source_record_id"]
                    frame, binding = candidate["frame"] || {}, candidate["input_binding"] || {}
                    if offsets.nil?
                        next unless !model.empty? && frame["kind"] == "harmonic_mean" && candidate["set_id"] == model["set_id"] && own_source?(source, model)
                        next unless binding["set_id"] == model["set_id"] && binding["constant_set_sha256"] == binding_digest(model)
                    else
                        method = candidate["method"]
                        next unless %w[noaa_subordinate_reference_datums_v1 noaa_subordinate_mtl_msl_proxy_v1].include?(method) && frame["kind"] == "unknown" &&
                            frame["name"] == "NOAA subordinate MLLW" && (offsets["datum"] || {})["zero_name"] == "MLLW"
                        native = (candidate["basis"] || {})["native_offsets"] || {}
                        keys = %w[reference_station_id height_adjusted_type height_offset_high height_offset_low time_offset_high_min time_offset_low_min]
                        next unless keys.all? { |key| native.key?(key) && native[key] == offsets[key] }
                        next if !offsets["source_record_id"].nil? && %w[source source_record_id source_version].any? { |key| offsets[key] != source[key] }
                        own, reference = binding["published_offsets"] || {}, binding["published_reference"] || {}
                        next unless %w[source source_record_id source_version].all? { |key| own[key] == source[key] } && reference["native_station_id"] == offsets["reference_station_id"]
                        reference_station = release.send(:active_station, reference["native_station_id"])
                        next unless reference_station && Array(reference_station.raw["source_records"]).any? { |record|
                            record["source"] == reference["source"] && record["source_record_id"] == reference["source_record_id"] && Array(record["retained_datums"]).any? { |datum|
                                datum["kind"] == "published" && (datum["input_binding"] || {})["sha256"] == reference["sha256"] && (datum["input_binding"] || {})["source_url"] == reference["source_url"]
                            }
                        }
                        next unless [own, reference].all? { |proof| proof["response_json"].is_a?(String) && Digest::SHA256.hexdigest(proof["response_json"]) == proof["sha256"] }
                        published, reference_body = response_object(own["response_json"]), response_object(reference["response_json"])
                        endpoint = "https://api.tidesandcurrents.noaa.gov/mdapi/prod/webapi/stations/"
                        next unless published.is_a?(Hash) && reference_body.is_a?(Hash) && own["source_url"] == endpoint + source["source_record_id"] + "/tidepredoffsets.json" &&
                            published["refStationId"] == reference["source_record_id"] && own["reference_source_record_id"] == reference["source_record_id"] &&
                            reference_body["self"] == endpoint + reference["source_record_id"] + "/datums.json" && reference_body["units"] == "meters" &&
                            (candidate["basis"] || {})["reference_epoch"] == reference_body["epoch"]
                        operation = published["heightAdjustedType"]
                        factor = operation == "F" ? 0.3048 : 1.0
                        adjustments = [["height_offset_high", "heightOffsetHighTide", factor], ["height_offset_low", "heightOffsetLowTide", factor],
                                       ["time_offset_high_min", "timeOffsetHighTide", 1.0], ["time_offset_low_min", "timeOffsetLowTide", 1.0]]
                        next unless %w[R F].include?(operation) && offsets["height_adjusted_type"] == (operation == "F" ? "A" : "R") && adjustments.all? { |native_key, field, scale|
                            finite_height?(published[field]) && (published[field] * scale - offsets[native_key]).abs <= 1e-12
                        }
                        if method == "noaa_subordinate_mtl_msl_proxy_v1"
                            proof_basis = candidate["basis"] || {}
                            next unless proof_basis["approximation"] == "approximation: MTL used as MSL proxy, subordinate-derived" && proof_basis["proxy_of"] == "derived_mtl" &&
                                proof_basis["never_default"] == true && (candidate["reliability"] || {})["status"] == "low"
                        end
                    end
                    (candidate["values"] || {}).each do |key, value|
                        next if %w[mn gt dhq dlq hwi lwi].include?(key) || named.key?(key) || !finite_height?(value)
                        (additions[key] ||= []) << [value, candidate]
                    end
                end
            end
            observed_datum_candidates(station, constants).each { |key, candidates| additions[key] ||= candidates } if offsets.nil?
            additions.each do |key, candidates|
                next if named.key?(key) || %w[mn gt dhq dlq hwi lwi].include?(key)
                if candidates.length != 1
                    semantic = ->(candidate) { candidate.reject { |field, _| field == "input_binding" } }
                    next unless candidates.all? { |value, candidate| candidate["kind"] == "computed" && value == candidates.first[0] && semantic.call(candidate) == semantic.call(candidates.first[1]) }
                    encoded = candidates.map { |_, candidate| binding_json(candidate) }.sort
                    provenance = encoded.map { |value| "retained source " + candidates.first[1]["source_record_id"] + "; candidate SHA256 " + Digest::SHA256.hexdigest(value) }
                    value, candidate = candidates.min_by { |item| binding_json(item[1]) }
                    reliability = candidate["reliability"] || {}
                    candidate = candidate.merge("reliability" => reliability.merge("limitations" => Array(reliability["limitations"]) + provenance))
                    candidates = [[value, candidate]]
                end
                value, candidate = candidates.first
                reliability = candidate["reliability"] || {}
                label = (candidate["basis"] || {})["approximation"]
                flags = [reliability["status"], label].reject { |flag| flag.nil? || flag == false || flag == "" } + Array(reliability["limitations"])
                named[key] = value
                basis[key] = {"kind" => candidate["kind"], "method" => candidate["method"], "uncertainty_m" => candidate["uncertainty_m"], "flags" => flags,
                    "data_span" => candidate["window"], "_retained" => true, "_retained_mean" => offsets.nil? && !candidate["_observed_bound"]}
            end
            effective = raw.merge("named" => named, "basis" => basis)
            return effective unless offsets.nil?
            effective = ticon_msl_datums(station, constants, published_msl_datums(station, constants, effective))
            own_series_stnd(station, constants, chs_mwl_datums(release, station, constants, effective))
        end

        def datum_metadata(context, key, basis)
            context.datum_name, context.datum_kind, context.datum_uncertainty = key, basis["kind"], basis["uncertainty_m"]
            if basis["_retained"]
                context.datum_method = basis["method"]
                context.datum_flags = Array(basis["flags"])
            end
        end

        def observed_monthly_profiles(station)
            profiles, ambiguous = {}, []
            Array(station.raw["source_records"]).each do |source|
                model_source = {"ticon" => "ticon-4", "gesla" => "gesla-fit"}[source["source"]]
                next unless model_source
                Array(source["retained_datums"]).each do |candidate|
                    binding = candidate["input_binding"] || {}
                    model = station.constant_set(candidate["set_id"])
                    next unless candidate["kind"] == "observed" && candidate["method"] == "monthly_tabulation" && candidate["units"] == "m" && candidate["uncertainty_m"].nil? &&
                        (candidate["frame"] || {})["kind"] == "gauge_zero" && model && model.source == model_source && model.quantity == :water_level && published_own_source?(source, model.raw) &&
                        candidate["source_record_id"] == source["source_record_id"] && binding["station_id"] == station.station_id && binding["set_id"] == model.set_id &&
                        binding["source_record_id"] == source["source_record_id"] && binding["time_base"] == model.raw["time_base"] && binding["fit_segment"] == model.raw["fit_segment"] &&
                        %w[zero zero_name msl_offset_m].all? { |key| (binding["original_zero"] || {}).key?(key) && binding["original_zero"][key].nil? } &&
                        %w[member_sha256 fit_sha256].all? { |key| binding_hash?(binding[key]) }
                    window = candidate["window"] || {}
                    begin
                        start, stop = Date.iso8601(window.fetch("start")), Date.iso8601(window.fetch("end"))
                        next unless start.day == 1 && stop == Date.new(start.year, start.month, -1) && Array((candidate["basis"] || {})["counted_months"]) == [start.strftime("%Y-%m")]
                    rescue ArgumentError, TypeError, KeyError
                        next
                    end
                    msl = (candidate["values"] || {})["msl"]
                    next unless finite_height?(msl)
                    identity = {"set_id" => model.set_id, "window" => window}
                    %w[source source_record_id source_version source_model].each { |key| identity[key] = source[key] }
                    %w[member_sha256 fit_sha256].each { |key| identity[key] = binding[key] }
                    handle = station.station_id + "/observed-monthly/" + binding_digest(identity)
                    profile = {"offset_id" => handle, "model" => model, "source" => source, "candidate" => candidate, "msl" => msl,
                        "order" => [-(stop - start).to_i, -stop.jd, model.set_id == station.raw["recommended_set_id"] ? 0 : 1, model.set_id]}
                    ambiguous << handle if profiles.key?(handle) && profiles[handle]["candidate"] != candidate
                    profiles[handle] = profile
                end
            end
            profiles.reject { |handle, _| ambiguous.include?(handle) }.values.sort_by { |profile| profile["order"] }
        end
    end
end
