require_relative "retained"

class OpenTideConstants
    module Predict
        Context = Struct.new(:station, :constants, :table, :method, :reference, :reference_bin, :bin_number, :offsets,
                             :selected_offset_id, :total, :minor, :current_bin, :sigma, :datum_name, :datum_kind, :datum_uncertainty,
                             :datum_method, :datum_flags, :omitted, :profile_info, keyword_init: true)
        module_function
        def astro_table(release, id = nil)
            release.send(:check_open!)
            raise InvalidArgumentError, "astro table id must be a string" unless id.nil? || id.is_a?(String)
            id ||= release.conventions.find { |c| c.raw["astro_table_id"] }&.raw&.fetch("astro_table_id")
            return nil unless id
            raw = Array(release.instance_variable_get(:@meta)["astro_tables"]).find { |t| t["astro_table_id"] == id }
            raw && AstroTable.new(raw)
        end
        def station_for(release, station)
            release.send(:check_open!)
            return release.require_station(station) if station.is_a?(String)
            raise InvalidArgumentError, "station must be a Station or station id" unless station.is_a?(Station)
            release.send(:own_station!, station, "prediction")
            release.require_station(station.station_id)
        end
        def options(set_id, datum = nil, bin_number = nil)
            raise InvalidArgumentError, "set_id must be a string" unless set_id.nil? || set_id.is_a?(String)
            raise InvalidArgumentError, "datum must be a string" unless datum.nil? || datum.is_a?(String)
            unless bin_number.nil? || bin_number.is_a?(Integer) && bin_number.between?(1, 2**53 - 1)
                raise InvalidArgumentError, "bin_number must be an integer from1to2^53-1"
            end
        end
        def window(start, stop, step = nil)
            first, last = instant(start), instant(stop)
            raise InvalidArgumentError, "start must not be after stop" if first > last
            raise InvalidArgumentError, "step_s must be a positive integer" unless step.nil? || step.is_a?(Integer) && step > 0
            [first, last]
        end
        def chosen(release, station, set_id)
            return station.recommended_set if set_id.nil?
            constants = station.constant_set(set_id)
            raise InvalidArgumentError, "set_id #{set_id.inspect} is not a set of #{station.station_id}" unless constants
            if release.instance_variable_get(:@commercial_only) && constants.licence.commercial_use != true
                raise InvalidArgumentError, "commercial_only refuses set_id"
            end
            constants
        end
        def validate_astronomy_correction(constants, quantity)
            correction = constants.raw["astronomy_correction"]
            if correction && (correction != "source_daily_utc_noon" || quantity != "water_level")
                raise UnsupportedError, "unsupported astronomy correction #{correction}"
            end
        end
        def table_for(release, constants)
            convention = constants.convention
            unless convention.v0_model == "schureman_tcd" && convention.nodal_handling == :f_u_at_prediction
                raise UnsupportedConventionError, "unsupported convention #{convention.convention_id}"
            end
            ident = convention.raw["astro_table_id"] || ""
            table = astro_table(release, ident) || (raise NoAstroTableError, "release #{release.datestamp} has no astro table \"#{ident}\" for convention \"#{convention.convention_id}\". Format 1.0 requires astro_tables when a convention uses f_u_at_prediction; this file was written before that revision or is invalid.")
            raw = table.instance_variable_get(:@raw)
            unless raw["v0_model"] == convention.v0_model && (convention.tables_sha256.nil? || raw["tables_sha256"] == convention.tables_sha256)
                raise UnsupportedConventionError, "astro table #{ident} is incompatible with convention #{convention.convention_id}"
            end
            table
        end
        def unavailable(missing)
            raise DatumUnavailableError.new("datum is missing #{missing}", missing: missing)
        end
        def datum_term(raw, datum, context, published: false)
            datum ||= "mean_level"
            if datum == "mean_level" && !published
                context.datum_name = datum
                return 0.0
            end
            d = raw || {}
            named, basis = d["named"] || {}, d["basis"] || {}
            if !published && named.key?(datum) && (basis[datum] || {})["_retained_mean"]
                datum_metadata(context, datum, basis[datum])
                return -named[datum]
            end
            mean = d["zero"] == "harmonic_mean" && !published ? 0.0 : d["msl_offset_m"]
            unavailable("msl_offset_m") if mean.nil?
            if datum == "zero" && !published
                context.datum_name = d["zero_name"] || d["zero"] || "unknown"
                return mean
            end
            key = datum == "chart" ? d["chart_datum"] : datum
            unavailable("chart_datum") if datum == "chart" && key.nil?
            unavailable(key) unless named.key?(key)
            b = basis[key] || {}
            unavailable("published chart datum") if published && b["kind"] != "published"
            datum_metadata(context, key, b)
            mean - named[key]
        end
        def subordinate_datum(offsets, datum, context)
            d = offsets["datum"] || {}
            named, basis = d["named"] || {}, d["basis"] || {}
            chart = d["chart_datum"]
            key = datum.nil? || datum == "chart" ? chart : datum
            term = if datum.nil? || datum == "chart" then 0.0 elsif named.key?(key) then named.fetch(chart, 0.0) - named[key] else unavailable(datum) end
            b = basis[key] || {}
            datum_metadata(context, key, b)
            term
        end
        def reference(release, offsets, quantity, bin_number = nil)
            ident = offsets["reference_station_id"]
            station = release.station(ident)
            constants = station&.constant_sets(include_no_constants: true)&.find do |s|
                s.quantity == quantity.to_sym && %i[ok flagged].include?(s.qc_status) && (quantity == "water_level" ? s.source == "noaa" : Array(s.raw["current_bins"]).any? { |b| b["bin"] == bin_number })
            end
            raise ReferenceUnavailableError.new("reference #{ident} has no usable set", reference_station_id: ident) unless constants
            if release.instance_variable_get(:@commercial_only)
                [offsets["licence_id"], constants.licence.licence_id].compact.each do |id|
                    unless release.licence(id)&.commercial_use == true
                        raise ReferenceUnavailableError.new("commercial_only refuses reference licence #{id}", reference_station_id: ident)
                    end
                end
            end
            [station, constants]
        end
        def current_bin(station, bins, requested)
            selected = requested || station.raw["default_current_bin"] || bins.map { |b| b["bin"] }.min
            bins.find { |b| b["bin"] == selected } || (raise BinNotFoundError, "bin_number #{selected} not available")
        end
        def current_context(context, row)
            context.current_bin = row
            azimuth, flood = row.fetch("azimuth_deg", 0.0), row["mean_flood_dir_deg"]
            context.sigma = flood.nil? || Math.cos((azimuth - flood) * RAD) >= 0 ? 1.0 : -1.0
            context.total = Sum.new(context.table, row["constituents"] || [], amplitude: "major_amplitude_ms", phase: "major_phase_deg", mean: row.fetch("mean_major_ms", 0.0))
            context.minor = Sum.new(context.table, row["constituents"] || [], amplitude: "minor_amplitude_ms", phase: "minor_phase_deg", mean: row.fetch("mean_minor_ms", 0.0))
        end
        def context(release, station, quantity, set_id, datum = nil, bin_number = nil, series: false, offset_id: nil)
            station = station_for(release, station)
            options(set_id, datum, bin_number)
            raise InvalidArgumentError, "offset_id must be a string" unless offset_id.nil? || offset_id.is_a?(String)
            raise InvalidArgumentError, "set_id and offset_id are mutually exclusive" if offset_id && set_id
            constants = chosen(release, station, set_id)
            monthly = nil
            if offset_id&.start_with?(station.station_id + "/observed-monthly/")
                monthly = observed_monthly_profiles(station).find { |profile| profile["offset_id"] == offset_id }
                raise InvalidArgumentError, "offset_id not an authenticated monthly profile of station" unless monthly
                raise QuantityMismatchError, "monthly observed offsets need water_level" unless quantity == "water_level"
                constants = chosen(release, station, monthly["model"].set_id)
                licence = release.licence(monthly["source"]["licence_id"])
                raise InvalidArgumentError, "commercial_only refuses offset_id" if release.instance_variable_get(:@commercial_only) && (!licence || licence.commercial_use != true)
            end
            usable = constants && %i[ok flagged].include?(constants.qc_status)
            tide, currents = station.raw.values_at("subordinate_offsets", "current_offsets")
            if offset_id && monthly.nil?
                tide = Release.subordinate_offset_models(station.raw)[offset_id]
                raise InvalidArgumentError, "offset_id not a profile of station" unless tide
                usable = false
            end
            historical = tide && tide["offset_id"]
            e = release.instance_variable_get(:@by_id)[station.station_id]
            better = historical && offset_id.nil? && (e.sets.any? { |cs| cs["set_id"] == e.eff_id && %w[ok flagged].include?(cs["qc_status"]) } || !release.send(:eligible_paths, e, false, false, historical: false).empty?)
            mixed_current = false
            if quantity == "current" && set_id.nil? && currents && !currents.empty?
                harmonic_bins = usable && constants.quantity == :current ? constants.raw["current_bins"] || [] : []
                effective_bin = bin_number || station.raw["default_current_bin"] || (harmonic_bins.empty? ? currents : harmonic_bins).map { |row| row["bin"] }.min
                mixed_current = !harmonic_bins.any? { |row| row["bin"] == effective_bin } && currents.any? { |row| row["bin"] == effective_bin }
            end
            if quantity == "current" && set_id.nil? && offset_id.nil? && !(usable && constants.quantity == :current) && (currents.nil? || currents.empty?)
                source = station.source_records.find do |record|
                    metadata = record.original_metadata
                    %w[chs-current-metadata chs-tide-current-tables].include?(record.source) && metadata["quantity"] == "current" &&
                        metadata["published_harmonics"] == false && metadata["runtime_provider"] == "CHS IWLS" &&
                        %w[available identity_unresolved].include?(metadata["runtime_status"])
                end
                if source
                    metadata = source.original_metadata
                    fields = %w[runtime_provider runtime_station_id runtime_provider_station_id historical_current_station_id runtime_status]
                    detail = fields.filter_map { |key| "#{key}=#{metadata[key]}" unless metadata[key].nil? }.join("; ")
                    raise NoConstantsError, "No bundled current constants; #{detail}. #{metadata['runtime_licence_note']}"
                end
            end
            if mixed_current || set_id.nil? && !usable && (station.type == :subordinate || offset_id && monthly.nil?) && (tide && !better || currents && !currents.empty?)
                if tide
                    raise QuantityMismatchError, "tide offsets need water_level" unless quantity == "water_level"
                    kind = tide["height_adjusted_type"]
                    raise InvalidArgumentError, "height_adjusted_type #{kind.inspect} must be R or A" unless %w[R A].include?(kind)
                    raise HistoricalOffsetsExcludedError, "historical_offsets_policy=exclude refuses historical prediction" if historical && release.historical_offsets_policy == :exclude
                    ref, constants = reference(release, tide, quantity)
                    require_historical(release, tide, constants) if historical
                    validate_astronomy_correction(constants, quantity)
                    table = table_for(release, constants)
                    c = Context.new(station: station, constants: constants, table: table, method: "harmonic", reference: ref, offsets: tide, selected_offset_id: offset_id)
                    daily = constants.raw["astronomy_correction"] == "source_daily_utc_noon"
                    Sum.new(table, constants.raw["constituents"] || [], daily: daily)
                    ref_term = datum_term(constants.raw["datum"], "chart", Context.new, published: true)
                    sub_term = subordinate_datum(tide.merge("datum" => retained_datum(release, station, offsets: tide)), datum, c)
                    if offset_id && !historical
                        basis = (((tide["datum"] || {})["basis"] || {})[c.datum_name] || {})
                        finding = (basis["fallback"] || {})["otc_finding"]
                        if finding
                            c.datum_method = basis["method"]
                            c.datum_flags = Array(c.datum_flags) + [finding]
                        end
                    end
                    high_t, low_t = %w[high low].map { |k| tide["time_offset_#{k}_min"] || 0.0 }
                    identity = kind == "R" ? 1.0 : 0.0
                    high_h, low_h = %w[high low].map { |k| tide["height_offset_#{k}"].nil? ? identity : tide["height_offset_#{k}"] }
                    raise InvalidArgumentError, "height_offset ratio must be positive" if kind == "R" && (high_h <= 0 || low_h <= 0)
                    if high_t == low_t && high_h == low_h
                        c.method = "folded_offsets"
                        multiplier, add = kind == "R" ? [high_h, 0.0] : [1.0, high_h]
                        c.total = Sum.new(table, constants.raw["constituents"] || [], mean: multiplier * ref_term + add + sub_term, multiplier: multiplier, shift_hours: high_t / 60.0, daily: daily)
                    else
                        c.method = "offsets"
                        c.total = Sum.new(table, constants.raw["constituents"] || [], mean: ref_term, daily: daily)
                        c.offsets = tide.merge("_subterm" => sub_term)
                        raise ExtremesOnlyError, "high and low offsets differ; no exact curve" if series
                    end
                    return c
                end
                raise QuantityMismatchError, "current offsets need current" unless quantity == "current"
                entry = current_bin(station, currents, bin_number)
                ref, constants = reference(release, entry, quantity, entry["reference_bin"])
                validate_astronomy_correction(constants, quantity)
                c = Context.new(station: station, constants: constants, table: table_for(release, constants), method: "offsets", reference: ref, reference_bin: entry["reference_bin"], bin_number: entry["bin"], offsets: entry)
                current_context(c, current_bin(ref, constants.raw["current_bins"] || [], c.reference_bin))
                raise ExtremesOnlyError, "subordinate currents provide events only" if series
                return c
            end
            raise NoConstantsError, "no usable constants#{release.instance_variable_get(:@commercial_only) ? ' (commercial_only)' : ''}" unless usable
            raise QuantityMismatchError, "#{quantity} requires that quantity" unless constants.quantity == quantity.to_sym
            validate_astronomy_correction(constants, quantity)
            c = Context.new(station: station, constants: constants, table: table_for(release, constants), method: "harmonic")
            if quantity == "water_level"
                c.total = Sum.new(c.table, constants.raw["constituents"] || [], daily: constants.raw["astronomy_correction"] == "source_daily_utc_noon")
                if monthly.nil?
                    c.total.mean = datum_term(retained_datum(release, station, constants), datum, c)
                else
                    candidate = monthly["candidate"]
                    window = candidate["window"]
                    flags = ["low", "model mean = this window’s MSL; window #{window['start']} to #{window['end']} disclosed; not a tidal-epoch datum",
                             "never default; explicit offset_id only", "offset_id " + monthly["offset_id"],
                             "source member SHA256 " + candidate["input_binding"]["member_sha256"],
                             "source fit SHA256 " + candidate["input_binding"]["fit_sha256"]] + Array((candidate["reliability"] || {})["limitations"])
                    provenance = {"kind" => "observed", "method" => "monthly_observed_msl_binding", "uncertainty_m" => nil,
                        "flags" => flags, "_retained" => true, "_retained_mean" => true}
                    named = (candidate["values"] || {}).filter_map { |key, value| [key, value - monthly["msl"]] if !%w[mn gt dhq dlq hwi lwi].include?(key) && finite_height?(value) }.to_h
                    c.selected_offset_id = monthly["offset_id"]
                    c.datum_method, c.datum_flags = provenance["method"], flags
                    c.total.mean = datum_term({"zero" => "harmonic_mean", "named" => named, "basis" => named.to_h { |key, _| [key, provenance] }}, datum, c)
                end
            else
                row = current_bin(station, constants.raw["current_bins"] || [], bin_number)
                c.bin_number = row["bin"]
                current_context(c, row)
            end
            c
        end
        def require_historical(release, offsets, constants)
            Release.check_historical_offsets!(offsets, "prediction")
            binding = offsets.dig("provenance", "reference_binding")
            eligible = constants.set_id.start_with?(offsets["reference_station_id"] + "/") && constants.source == "noaa" && constants.source_record_id == binding["noaa_id"] && constants.quantity == :water_level && constants.qc_status == :ok && constants.fallback.nil?
            d = constants.raw["datum"] || {}
            eligible &&= constants.convention.v0_model == "schureman_tcd" && constants.convention.nodal_handling == :f_u_at_prediction && d["chart_datum"] == "mllw" && !d["msl_offset_m"].nil? && d.dig("named", "mllw") == 0.0 && d.dig("basis", "mllw", "kind") == "published"
            raise NoConstantsError, "historical offsets ineligible" unless eligible
        end
        def validate_units(units, default)
            allowed = default == "meters" ? %w[meters feet] : ["m/s", "knots"]
            raise InvalidArgumentError, "units must be #{allowed.join(' or ')}" unless allowed.include?(units)
        end
        def present_units(item, units)
            fields = item.instance_variables.to_h { |field| [field.to_s.delete_prefix("@").to_sym, item.instance_variable_get(field)] }
            item.class.new(**fields.merge(units: units))
        end
        def result(release, c, klass, items, datum = nil, units: nil)
            units ||= [HeightSeries, ExtremeList].include?(klass) ? "meters" : "m/s"
            items = items.map { |item| present_units(item, units) }
            fields = {items: items, units: units, station_id: c.station.station_id, timezone: c.station.timezone, method: c.method.to_sym, set_id: c.constants.set_id, convention_id: c.constants.convention.convention_id, astro_table_id: c.table.instance_variable_get(:@raw)["astro_table_id"], reference_station_id: c.reference&.station_id, reference_bin: c.reference_bin, datum: datum, datum_name: c.datum_name, datum_kind: c.datum_kind, datum_uncertainty_m: c.datum_uncertainty, release: release.datestamp, algorithm: "otc-predict-1"}
            model = c.station.constant_set(c.constants.set_id)
            retained_id = c.selected_offset_id || (c.offsets && c.offsets["offset_id"])
            retained = Release.subordinate_offset_models(c.station.raw)[retained_id]
            if c.profile_info && (model || retained)
                fields.merge!(c.profile_info)
            end
            fields[:source] = c.constants.source if c.constants
            fields[:source] = retained["source"] || fields[:source] if retained
            fields[:bin_number] = c.bin_number if [CurrentSeries, CurrentEventList].include?(klass)
            fields[:omitted_event_types] = c.omitted if klass == CurrentEventList
            if [HeightSeries, ExtremeList].include?(klass)
                fields[:source_note] = (["Retained datum method: #{c.datum_method}"] + Array(c.datum_flags)).join("; ") if c.datum_method
                fields[:offset_id] = c.selected_offset_id if c.selected_offset_id && c.offsets.nil?
                if c.selected_offset_id && c.offsets && c.offsets["offset_id"].nil?
                    fields.merge!(set_id: nil, source: c.offsets["source"] || c.constants.source, offset_id: c.selected_offset_id,
                                  reference_set_id: c.constants.set_id, reference_source_version: c.constants.source_version)
                    fields[:source_note] = [fields[:source_note], "OTC subordinate-offset calculation; explicitly selected preserved profile; no transfer to own harmonic model."].compact.reject(&:empty?).join("; ")
                end
            end
            if [HeightSeries, ExtremeList].include?(klass) && c.offsets && c.offsets["offset_id"]
                o, v = c.offsets, c.offsets["vintage"]
                fields.merge!(set_id: nil, offset_id: o["offset_id"], offset_source: o["source"], offset_source_version: o["source_version"], historical_offsets: true, current_validity: v["current_validity"], current_accuracy: v["current_accuracy"], reference_set_id: c.constants.set_id, reference_source_version: c.constants.source_version, reference_2020_equivalence: v["reference_2020_equivalence"], source_note: "OTC historical-offset calculation using NOAA2020 parameters; retired NOAA profile; current validity unestablished; current accuracy unverified.")
            end
            klass.new(**fields)
        end
    end
end
class OpenTideConstants
    module Predict
        module_function
        def current_events(c, start, stop)
            current_event_candidates(c, start, stop, :events)
        end
        def unrounded_current_events(c, start, stop)
            current_event_candidates(c, start, stop, :unrounded_events)
        end
        def current_event_candidates(c, start, stop, event_source)
            total = Sum.new(c.table, c.current_bin["constituents"] || [], amplitude: "major_amplitude_ms", phase: "major_phase_deg", multiplier: c.sigma, mean: c.sigma * c.current_bin.fetch("mean_major_ms", 0.0))
            candidates = __send__(event_source, total, start, stop).filter_map do |t, kind, value|
                if kind == "high" && value > 0
                    [t, "max_flood", value, c.current_bin["mean_flood_dir_deg"]]
                elsif kind == "low" && value < 0
                    [t, "max_ebb", value, c.current_bin["mean_ebb_dir_deg"]]
                end
            end
            candidates.concat(__send__(event_source, total, start, stop, slack: true).map { |t, kind, _| [t, kind, 0.0, nil] })
            candidates.sort_by(&:first)
        end
        private_class_method :unrounded_current_events, :current_event_candidates
        def datum_info(set_id, raw)
            d = raw || {}
            named, basis = d["named"] || {}, d["basis"] || {}
            chart = named[d["chart_datum"]]
            levels = named.keys.sort.map do |key|
                b = basis[key] || {}
                control = b["control"] || {}
                epoch = b["epoch"]
                epoch = {"name" => epoch} if epoch.is_a?(String) && !epoch.empty?
                DatumLevel.new(key: key, value_m: named[key], above_chart_m: chart.nil? ? nil : named[key] - chart, kind: b["kind"], method: b["method"], source_name: b["source_name"], epoch: epoch, data_span: b["data_span"], control_station_id: control["station_id"], control_set_id: control["set_id"], control_source_id: control["source_id"], uncertainty_m: b["uncertainty_m"], uncertainty_basis: b["uncertainty_basis"], flags: b["flags"] || [], fallback: b["fallback"])
            end
            DatumInfo.new(set_id: set_id, zero: d["zero"], zero_name: d["zero_name"], chart_datum: d["chart_datum"], msl_offset_m: d["msl_offset_m"], levels: levels)
        end
    end
end
