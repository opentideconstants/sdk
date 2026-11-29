# frozen_string_literal: true

require 'json'
require 'digest'
require 'fileutils'

# The oracle is a separate implementation. It uses the bundled astronomy
# directly and never opens an SDK, a station database or a live source.
ORACLE_COMMIT = '7fb382e946155fc2097c6c5a570627e8bd4a3199'
ORACLE_FILES = {
    'lib/harmonics_strict.rb' => 'cd195a46e158561932c229a9b056bd1477ee847e01f76efb9b9e4a7550189bd8',
    'scripts/otc/vectors/lib/vector_generator.rb' => 'cd440d632f9306681a050a3734c1abce76c15506d5a34434ce8859756947cb6c',
    'scripts/otc/vectors/lib/case_oracle.rb' => '66d79aeae8d24a28990897091d86797c75e07c06686e9aeb6f459653c8ed41c9',
    'scripts/otc/vectors/lib/numerical_checks.rb' => '5cdb6e75869a020a7e77f8736104e49b25cd3efd7fe27b11663d92cb3fb4b92d'
}.freeze

abort 'usage: generate_synthetic.rb ORACLE_ROOT OUTPUT_DIRECTORY' unless ARGV.length == 2
oracle_root, output_directory = ARGV.map { |path| File.expand_path(path) }
ORACLE_FILES.each do |relative, expected|
    path = File.join(oracle_root, relative)
    abort "Oracle source does not match #{ORACLE_COMMIT}: #{relative}" unless File.file?(path) && Digest::SHA256.file(path).hexdigest == expected
end
require File.join(oracle_root, 'scripts/otc/vectors/lib/vector_generator')

class SyntheticVectors < OTCVectors::Generator
    def initialize(release, output)
        @release_path, @output = release, output
        @release = JSON.parse(File.read(release))
        @strict_source = STRICT_SOURCE
        require @strict_source
        @engine = Harmonics::Engine.allocate
        @checks = { 'problems' => [], 'hand_sums' => [], 'bands' => [] }
        @vectors = []
        @stations = @release.fetch('stations').to_h { |station| [station.fetch('station_id'), station] }
        @table = @release.fetch('astro_tables').fetch(0)
    end
end

module SyntheticInput
    SOURCE = 'synthetic-vector'
    # The public tide-subordinate resolver requires this source token on the parent set.
    TIDE_PARENT_SOURCE_TOKEN = 'noaa'
    LICENCE = 'synthetic-vector-fixture'
    TIDE_REFERENCES = [1, 3, 6, 8, 14].freeze
    TIDE_SUBORDINATES = {
        2 => [3, 'R', 0.91, 1.07, 2, 9],
        4 => [3, 'R', 0.83, 0.96, 11, 19],
        5 => [6, 'A', -0.271, 0.065, -37, -21],
        7 => [8, 'R', 1.13, 1.13, -14, -14],
        13 => [1, 'A', 0.073, 0.073, -18, -18]
    }.freeze
    CURRENT_REFERENCES = { 10 => [1], 11 => [15, 1], 12 => [6, 1] }.freeze
    # A strong semidiurnal term plus weaker diurnal, shallow-water and long-period terms.
    PRIMARY = { 'M2' => 0.684, 'S2' => 0.107, 'N2' => 0.073, 'K1' => 0.084,
                'O1' => 0.058, 'M4' => 0.014, 'MA2' => 0.018, 'MB2' => 0.023 }.freeze
    DATUM_LEVELS = {
        'dtl' => 1.173, 'hat' => 2.873, 'lat' => -0.613, 'mhhw' => 2.261,
        'mhw' => 2.047, 'mllw' => 0.0, 'mlw' => 0.347, 'msl' => 1.203,
        'mtl' => 1.197, 'navd88' => 0.421, 'stnd' => -0.729
    }.freeze
    TIMEZONES = %w[UTC Europe/Oslo Europe/Dublin Asia/Singapore Pacific/Auckland].freeze

    def self.id(number)
        format('OTC-V-SYNTHETIC-%02d', number)
    end

    def self.formula(number, index, multiplier)
        ((number * 47 + index * multiplier) % 360) + 0.125
    end

    def self.terms(names, speeds, seed, current:)
        names.each_with_index.map do |name, index|
            leading = PRIMARY.fetch(name, 0.0011 + (index % 7) * 0.00031)
            amplitude = (leading * (0.67 + seed * 0.023)).round(7)
            phase = formula(seed, index, 37)
            generic = { 'name' => name, 'speed_deg_per_hour' => speeds.fetch(name) }
            if current
                generic.merge('major_amplitude_ms' => amplitude, 'major_phase_deg' => phase,
                    'minor_amplitude_ms' => seed == 11 ? 0.0 : (amplitude * 0.17).round(7),
                    'minor_phase_deg' => formula(seed, index, 61))
            else
                generic.merge('amplitude_m' => amplitude, 'phase_deg' => phase)
            end
        end
    end

    def self.datum(number, subordinate: false)
        named = DATUM_LEVELS.to_h { |name, level| [name, (level * (0.83 + number * 0.041)).round(6)] }
        named.delete('navd88') if number == 1
        named.reject! { |name, _| %w[hat lat].include?(name) } if subordinate
        response = { 'chart_datum' => 'mllw', 'zero' => 'chart_datum', 'zero_name' => 'MLLW',
                     'named' => named, 'basis' => named.to_h do |name, _|
                         [name, { 'kind' => 'published', 'method' => 'source', 'source_name' => "Synthetic #{name.upcase}" }]
                     end }
        response['msl_offset_m'] = named.fetch('msl') unless subordinate
        response
    end

    def self.bin(number, bin, names, speeds)
        azimuth = formula(number, bin, 29)
        { 'bin' => bin, 'azimuth_deg' => azimuth, 'depth_m' => (0.47 + bin * 1.73).round(2),
          'depth_type' => number == 10 ? 'below_surface' : 'below_chart_datum',
          'mean_minor_ms' => number == 10 ? 0.0 : 0.019 - bin * 0.001,
          'mean_major_ms' => (number - bin) * 0.0039,
          'mean_flood_dir_deg' => azimuth, 'mean_ebb_dir_deg' => (azimuth + 180) % 360,
          'constituents' => terms(names, speeds, number + bin, current: true) }
    end

    def self.station(number, speeds)
        sid = id(number)
        tide = TIDE_REFERENCES.include?(number)
        current = CURRENT_REFERENCES[number]
        station = { 'station_id' => sid, 'status' => 'active', 'name' => format('Synthetic vector station %02d', number),
                    'country' => nil, 'lat' => (-3.5 + number * 0.119).round(3), 'lon' => (-26.4 + number * 0.179).round(3),
                    'timezone' => TIMEZONES[number % TIMEZONES.length], 'type' => tide || current ? 'reference' : 'subordinate',
                    'aliases' => {}, 'recommended_set_id' => nil, 'constant_sets' => [] }
        if tide || current
            parent = TIDE_SUBORDINATES.values.any? { |reference, *| reference == number }
            source = parent ? TIDE_PARENT_SOURCE_TOKEN : SOURCE
            set_id = "#{sid}/#{source}"
            names = speeds.keys.reject { |name| %w[MA2 MB2].include?(name) }
            names = names.take(37)
            names = (names + %w[MA2 MB2]).uniq if number == 14
            names = (%w[M2 S2 N2 K1 O1 M4] + names).uniq.take(25) if current
            set = { 'set_id' => set_id, 'source' => source, 'source_record_id' => sid, 'source_version' => 'synthetic-fixture-1',
                    'source_type' => 'model', 'quantity' => tide ? 'water_level' : 'current',
                    'convention_id' => 'synthetic-greenwich-utc', 'licence_id' => LICENCE, 'qc_status' => 'ok',
                    'provenance' => { 'selection_reason' => 'Deterministic synthetic fixture; no measurements.',
                                      'build' => { 'build_commit' => ORACLE_COMMIT } },
                    'constituents' => tide ? terms(names, speeds, number, current: false) : [] }
            if tide
                set['datum'] = datum(number)
            else
                set['current_bins'] = current.map { |bin_id| bin(number, bin_id, names, speeds) }
                station['default_current_bin'] = 1
            end
            station['constant_sets'] << set
            station['recommended_set_id'] = set_id
        elsif (config = TIDE_SUBORDINATES[number])
            reference, adjustment, high, low, high_delay, low_delay = config
            offsets = { 'reference_station_id' => id(reference), 'licence_id' => LICENCE,
                        'height_adjusted_type' => adjustment, 'height_offset_high' => high, 'height_offset_low' => low,
                        'time_offset_high_min' => high_delay, 'time_offset_low_min' => low_delay }
            offsets['datum'] = datum(number, subordinate: true) if number == 7
            station['subordinate_offsets'] = offsets
        else
            station['default_current_bin'] = 1
            station['current_offsets'] = [{ 'bin' => 1, 'reference_bin' => 1, 'reference_station_id' => id(10),
                                            'depth_type' => 'unknown', 'depth_m' => nil, 'licence_id' => LICENCE,
                                            'mean_ebb_dir_deg' => 199.425, 'mean_flood_dir_deg' => 29.425,
                                            'flood_amp_ratio' => 0.84, 'ebb_amp_ratio' => 1.13,
                                            'time_adj_max_flood_min' => 32, 'time_adj_max_ebb_min' => 42,
                                            'time_adj_slack_before_flood_min' => 49, 'time_adj_slack_before_ebb_min' => 53 }]
        end
        station
    end

    def self.release(input)
        table = input.fetch('astro_tables').first
        speeds = table.fetch('constituents').to_h do |name, record|
            [name, record.fetch('speed_deg_per_hour')]
        end
        table_sha = table.fetch('tables_sha256')
        definitions = speeds.map do |name, speed|
            { 'name' => name, 'speed_deg_per_hour' => speed, 'constituent_table_version' => 'synthetic-fixture-1' }
        end
        input.merge('constituents' => definitions, 'release' => input.fetch('release').merge('source_versions' => { SOURCE => 'synthetic-fixture-1', TIDE_PARENT_SOURCE_TOKEN => 'synthetic-fixture-1' }),
            'conventions' => [{ 'convention_id' => 'synthetic-greenwich-utc',
                                'constituent_table_version' => 'synthetic-fixture-1',
                                'nodal_handling' => 'f_u_at_prediction', 'phase_reference' => 'greenwich_utc',
                                'v0_model' => 'schureman_tcd', 'astro_table_id' => table.fetch('astro_table_id'),
                                'tables_sha256' => table_sha }],
            'licences' => [{ 'licence_id' => LICENCE, 'spdx' => 'MIT', 'commercial_use' => true,
                             'provider' => 'OpenTideConstants',
                             'attribution' => 'OpenTideConstants synthetic test inputs.' },
                           input.fetch('licences').find { |licence| licence.fetch('licence_id') == 'otc-astronomy-cc-by-4.0' }],
            'stations' => (1..14).map { |number| station(number, speeds) })
    end
end

FileUtils.mkdir_p(output_directory)
release_path = File.join(output_directory, 'vectors-release.json')
vector_path = File.join(output_directory, 'vectors.json')
astronomy = JSON.parse(File.binread(File.join(__dir__, 'vectors-release.json')))
File.write(release_path, JSON.pretty_generate(SyntheticInput.release(astronomy)) + "\n")
SyntheticVectors.new(release_path, vector_path).run
