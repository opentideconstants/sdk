# frozen_string_literal: true

require 'json'
require 'digest'

ROOT = __dir__
SOURCES = File.join(ROOT, 'sources')
OUTPUT = File.join(ROOT, 'OTC_20261114.json')
EXPECTED_SHA256 = 'fc4e3bb07876ea97c70459a0b3514a263ee219335a2e9b80df53e32490ba23e1'
# Public source-input snapshot for this deterministic consumer fixture; not the original scientific producer.
BUILD_COMMIT = '7a09f2ed72b0ee1e4c0a41484af3a080285d1b40'
CONVENTION = 'public-checkapi-greenwich-v1'
TABLE_VERSION = 'public-congen-1.7-r2-1969-2021'
TABLE_ID = 'public-congen-1969-2021'
ASTRO_NAMES = {'LAM2' => 'LDA2', 'RHO' => 'RHO1', 'SIGMA1' => 'SIG1', 'THETA1' => 'THE1'}.freeze

def bytes(name)
    File.binread(File.join(SOURCES, name))
end

def json(name)
    JSON.parse(bytes(name))
end

def sha(name)
    Digest::SHA256.hexdigest(bytes(name))
end

def published(name, epoch: nil)
    result = {'kind' => 'published', 'method' => 'source', 'source_name' => name}
    result['epoch'] = epoch if epoch
    result
end

def provenance(names, reason)
    {'adapter_version' => '1.0.0', 'input_sha256' => names.map { |name| sha(name) },
     'selection_reason' => reason, 'build' => {'build_commit' => BUILD_COMMIT}}
end

def source_record(source, record_id, set_id, files, inventory_sha, detail, licence)
    {'source' => source, 'source_version' => '20261114', 'source_record_id' => record_id,
     'role' => 'published_harmonic_record', 'disposition' => 'retained', 'detail' => detail,
     'licence_id' => licence, 'published_set_ids' => [set_id],
     'provenance' => {'input_sha256' => files.map { |name| sha(name) }, 'inventory_sha256' => inventory_sha}}
end

inventory = json('inventory.json')
inventory.each do |input|
    raise "Public source drift: #{input.fetch('file')}" unless sha(input.fetch('file')) == input.fetch('sha256')
end
inventory_sha = sha('inventory.json')
public_astro = json('PUBLIC-VALUES.json')
raise 'Wrong public astronomy years' unless public_astro.fetch('years') == [1969, 2021]
resolve = lambda do |name|
    mapped = ASTRO_NAMES.fetch(name, name)
    public_astro.fetch('aliases').fetch(mapped, mapped)
end
speed = lambda { |name| public_astro.fetch('constituents').fetch(resolve.call(name)).fetch('speed') }

japan_input = json("synthetic-japan.json")
japan_terms = japan_input.fetch("constituents").map do |row|
    row.merge("speed_deg_per_hour" => speed.call(row.fetch("name")))
end
japan_id = "OTC-SYNTHETIC-JAPAN/model"
japan_reason = "Fictional Japanese-style station and harmonics for SDK tests; no agency measurements."
japan_datum = {"zero" => "chart_datum", "zero_name" => "Synthetic datum", "chart_datum" => "tide_table_datum", "msl_offset_m" => 0.9,
               "named" => {"tide_table_datum" => 0.0, "msl" => 0.9},
               "basis" => {"tide_table_datum" => published("Synthetic tide table datum"), "msl" => published("Synthetic MSL")}}
japan_set = {"set_id" => japan_id, "source" => "synthetic-japan", "source_type" => "model", "quantity" => "water_level", "source_record_id" => "synthetic-japan", "source_version" => "1",
             "convention_id" => CONVENTION, "licence_id" => "cc0-consumer-control", "qc_status" => "ok", "constituents" => japan_terms, "datum" => japan_datum,
             "provenance" => provenance(["synthetic-japan.json"], japan_reason)}
japan_record = source_record("synthetic-japan", "synthetic-japan", japan_id, ["synthetic-japan.json"], inventory_sha, japan_reason, "cc0-consumer-control")
japan_record["role"] = "reference"
japan_record["source_version"] = "1"
japan_station = {"station_id" => "OTC-SYNTHETIC-JAPAN", "status" => "active", "name" => "Sample Japan", "country" => "JPN", "lat" => 35.1, "lon" => 140.1,
                 "timezone" => "Asia/Tokyo", "type" => "reference", "recommended_set_id" => japan_id,
                 "constant_sets" => [japan_set], "source_records" => [japan_record]}

synthetic = json("synthetic-harmonics.json")
synthetic_reason = "Fictional SDK consumer fixture; no agency observations or predictions."
synthetic_tide_terms = synthetic.fetch("tide").map do |row|
    row.merge("speed_deg_per_hour" => speed.call(row.fetch("name")))
end
tide_id = "OTC-SYNTHETIC-TIDE/model"
synthetic_datum = {"zero" => "chart_datum", "zero_name" => "Synthetic datum", "chart_datum" => "mllw",
                   "msl_offset_m" => 1.1, "named" => {"mllw" => 0.0, "msl" => 1.1, "mhw" => 1.8},
                   "basis" => {"mllw" => published("Synthetic MLLW"), "msl" => published("Synthetic MSL"), "mhw" => published("Synthetic MHW")}}
tide_set = {"set_id" => tide_id, "source" => "synthetic-tide", "source_type" => "model", "quantity" => "water_level", "source_record_id" => "synthetic-tide", "source_version" => "1",
            "convention_id" => CONVENTION, "licence_id" => "cc0-consumer-control", "qc_status" => "ok", "constituents" => synthetic_tide_terms, "datum" => synthetic_datum,
            "provenance" => provenance(["synthetic-harmonics.json"], synthetic_reason)}
control = json("cc0-no-constants-control.json")
control["set_id"] = "OTC-SYNTHETIC-TIDE/consumer-test-control"
control["source"] = "consumer-test-control"
control["source_record_id"] = "cc0-empty-control"
control["licence_id"] = "cc0-consumer-control"
control["convention_id"] = CONVENTION
control["provenance"] = provenance(["cc0-no-constants-control.json"], "Synthetic EMPTY metadata control; no agency record or finding.")
control["qc_flags"].each { |flag| flag["reason"] = "Synthetic consumer test control only: " + flag.fetch("reason") }
control["record_issues"].each { |issue| issue["reason"] = "Synthetic consumer test control only: " + issue.fetch("reason") }
tide_record = source_record("synthetic-tide", "synthetic-tide", tide_id, ["synthetic-harmonics.json"], inventory_sha, synthetic_reason, "cc0-consumer-control")
tide_record["role"] = "reference"
tide_record["source_version"] = "1"
tide = {"station_id" => "OTC-SYNTHETIC-TIDE", "status" => "active", "name" => "Sample Tide", "country" => "USA", "lat" => 30.0, "lon" => -50.0,
        "timezone" => "America/Los_Angeles", "type" => "reference", "recommended_set_id" => tide_id, "constant_sets" => [tide_set, control], "source_records" => [tide_record]}

current_terms = synthetic.fetch("current").map do |row|
    row.merge("source_name" => row.fetch("name"), "speed_deg_per_hour" => speed.call(row.fetch("name")))
end
bin = {"bin" => 1, "depth_m" => 3.0, "depth_type" => "below_surface", "azimuth_deg" => 45.0,
       "mean_major_ms" => 0.02, "mean_minor_ms" => 0.01, "constituents" => current_terms}
current_id = "OTC-SYNTHETIC-CURRENT/model"
current_set = {"set_id" => current_id, "source" => "synthetic-current", "source_type" => "model", "quantity" => "current", "source_record_id" => "synthetic-current", "source_version" => "1",
               "convention_id" => CONVENTION, "licence_id" => "cc0-consumer-control", "qc_status" => "ok", "constituents" => [], "current_bins" => [bin],
               "provenance" => provenance(["synthetic-harmonics.json"], synthetic_reason)}
current_record = source_record("synthetic-current", "synthetic-current", current_id, ["synthetic-harmonics.json"], inventory_sha, synthetic_reason, "cc0-consumer-control")
current_record["role"] = "reference"
current_record["source_version"] = "1"
current = {"station_id" => "OTC-SYNTHETIC-CURRENT", "status" => "active", "name" => "Sample Current", "country" => "USA", "lat" => 31.0, "lon" => -51.0,
           "timezone" => "America/New_York", "type" => "reference", "default_current_bin" => 1, "recommended_set_id" => current_id, "constant_sets" => [current_set], "source_records" => [current_record]}

names = (japan_terms + synthetic_tide_terms + current_terms).map { |row| row.fetch('name') }.uniq.sort
astro_rows = names.to_h do |name|
    row = public_astro.fetch('constituents').fetch(resolve.call(name))
    raise "Wrong annual array length #{name}" unless row.fetch('f').length == 53 && row.fetch('v0u').length == 53
    [name, {'speed_deg_per_hour' => row.fetch('speed'), 'v0u_deg' => row.fetch('v0u'), 'f' => row.fetch('f')}]
end
table_sha = sha('congen-1969-2021.tcd')
release = {
    'format_version' => '1.0',
    'release' => {'datestamp' => '20261114', 'created' => '2026-11-14T00:00:00Z', 'source_versions' => {'synthetic-japan' => '1', 'synthetic-tide' => '1', 'synthetic-current' => '1', 'consumer-test-control' => '20991231'}, 'min_reader_version' => '1.0', 'fit_min_good_hours' => 360, 'concept_doi' => nil},
    'conventions' => [{'convention_id' => CONVENTION, 'phase_reference' => 'greenwich_utc', 'v0_model' => 'schureman_tcd', 'nodal_handling' => 'f_u_at_prediction', 'constituent_table_version' => TABLE_VERSION, 'tables_sha256' => table_sha, 'astro_table_id' => TABLE_ID}],
    'constituents' => names.map { |name| {'name' => name, 'speed_deg_per_hour' => speed.call(name), 'constituent_table_version' => TABLE_VERSION} },
    'astro_tables' => [{'astro_table_id' => TABLE_ID, 'v0_model' => 'schureman_tcd', 'tables_sha256' => table_sha, 'generator' => 'congen 1.7-r2 (XTide, David Flater), unchanged upstream catalog, after Schureman, Manual of Harmonic Analysis and Prediction of Tides, US C&GS Special Publication 98', 'first_year' => 1969, 'last_year' => 2021, 'constituents' => astro_rows}],
    'licences' => [
        {'licence_id' => 'cc0-consumer-control', 'spdx' => 'CC0-1.0', 'provider' => 'OpenTideConstants conformance fixtures', 'attribution' => 'Existing synthetic EMPTY no_constants metadata control from conformance/fixtures/good/OTC_20991231.2.json; no agency measurements or analysis findings.', 'url' => 'https://creativecommons.org/publicdomain/zero/1.0/', 'commercial_use' => true}
    ],
    'stations' => [japan_station, tide, current]
}
encoded = JSON.pretty_generate(release) + "\n"
digest = Digest::SHA256.hexdigest(encoded)
if ARGV == ['--check']
    raise 'Fixture bytes drifted from deterministic public inputs' unless File.binread(OUTPUT) == encoded.b
    raise 'Fixture pinned hash drifted' unless digest == EXPECTED_SHA256
    puts "PASS deterministic fixture #{digest}"
elsif ARGV.empty?
    File.binwrite(OUTPUT, encoded)
    puts "Generated #{File.basename(OUTPUT)} #{digest}"
else
    abort 'Usage: ruby generate.rb [--check]'
end
