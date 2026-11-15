# frozen_string_literal: true

require 'json'
require 'digest'
require 'cgi'

ROOT = __dir__
SOURCES = File.join(ROOT, 'sources')
OUTPUT = File.join(ROOT, 'OTC_20261114.json')
EXPECTED_SHA256 = '784fdb071d7d1d7eb09dc9dab4fc723e673a56a07a91e9343ae3864aa6248692'
# Public source-input snapshot for this deterministic consumer fixture; not the original scientific producer.
BUILD_COMMIT = '7a09f2ed72b0ee1e4c0a41484af3a080285d1b40'
CONVENTION = 'public-checkapi-greenwich-v1'
TABLE_VERSION = 'public-congen-1.7-r2-1969-2021'
TABLE_ID = 'public-congen-1969-2021'
JMA_NAMES = {'SIGMA1' => 'SIG1', 'THETA1' => 'THE1', 'LAMBDA2' => 'LDA2', 'M1' => 'M1C'}.freeze
ASTRO_NAMES = {'LAM2' => 'LDA2', 'RHO' => 'RHO1', 'SIGMA1' => 'SIG1', 'THETA1' => 'THE1'}.freeze
GREEK = {'σ' => 'SIGMA', 'ρ' => 'RHO', 'χ' => 'CHI', 'π' => 'PI', 'ψ' => 'PSI', 'φ' => 'PHI', 'θ' => 'THETA', 'μ' => 'MU', 'ν' => 'NU', 'λ' => 'LAMBDA'}.freeze
JMA_ATTRIBUTION = 'Source: Japan Meteorological Agency (気象庁) website, tide tables (https://www.data.jma.go.jp/kaiyou/db/tide/suisan/). Edited by OpenTideConstants (units converted to metres, phase lags converted to Greenwich).'
NOAA_ATTRIBUTION = "NOAA CO-OPS data (a U.S. Government work, not subject to copyright). Units converted to SI (feet to metres, cm/s to m/s) and constituent speeds set to the release's astro table by OpenTideConstants; not official NOAA material."

def bytes(name)
    File.binread(File.join(SOURCES, name))
end

def json(name)
    JSON.parse(bytes(name))
end

def sha(name)
    Digest::SHA256.hexdigest(bytes(name))
end

def text(html)
    CGI.unescapeHTML(html.gsub(/<[^>]+>/, '')).strip
end

def degree_minute(value)
    match = /\A(\d{1,3})゜(\d{1,2})'\z/.match(value)
    raise "Invalid published position #{value.inspect}" unless match && match[2].to_i < 60
    match[1].to_i + match[2].to_i / 60.0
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

# Existing JMA adapter conversion: source centimetres -> metres; local-meridian
# phase kappa -> Greenwich phase kappa - species * east longitude, then 3 decimals.
harms = bytes('jma-B3-2026.html').force_encoding('UTF-8')
raise 'JMA phase convention changed' unless harms.include?('遅角は現地子午線を基準にしています')
longitude = harms.match(/<h3>経度<\/h3>\s*<div[^>]*>\s*<ul>\s*(\d+)度\s*(\d+)分\s*(\d+)秒/)
raise 'Missing JMA phase longitude' unless longitude
lon_ref = longitude[1].to_i + longitude[2].to_i / 60.0 + longitude[3].to_i / 3600.0
raw_rows = harms.scan(/<tr><th align="left">(.*?)<\/th><th>\s*([0-9.]+)<\/th><td[^>]*>\s*([0-9.]+)<\/td><td[^>]*>\s*([0-9.]+)<\/td><\/tr>/)
raise 'JMA table must retain 60 rows' unless raw_rows.length == 60
dropped = []
jma_terms = raw_rows.filter_map do |symbol_html, raw_speed, amplitude, phase|
    symbol = CGI.unescapeHTML(symbol_html).sub(/\s*\(.*\)\s*$/, '').gsub(/<sub>(.*?)<\/sub>/, '\\1').strip
    name = symbol.each_char.map { |ch| GREEK.fetch(ch, ch) }.join.upcase
    if name == 'OQ2'
        dropped << {'source_name' => symbol, 'speed_deg_per_hour' => raw_speed.to_f, 'amplitude_m' => (amplitude.to_f / 100.0).round(6),
                    'reason' => "JMA OQ2 is 27.3416964 deg/h; the TCD's OQ2 is 27.3509801 and its twin OQ2-HORN is not a valid OTC constituent name"}
        next
    end
    canonical = JMA_NAMES.fetch(name, name)
    canonical_speed = speed.call(canonical)
    raise "JMA speed mismatch #{name}" unless (canonical_speed - raw_speed.to_f).abs <= 1e-6
    species = (canonical_speed / 15.0).round(half: :even)
    lag = ((phase.to_f - species * lon_ref) % 360.0).round(3, half: :even) % 360.0
    term = {'name' => canonical, 'speed_deg_per_hour' => canonical_speed, 'amplitude_m' => (amplitude.to_f / 100.0).round(6), 'phase_deg' => lag}
    term['source_name'] = symbol if symbol != canonical
    term
end
raise 'Expected 59 supported JMA terms' unless jma_terms.length == 59 && dropped.length == 1
station_cells = bytes('jma-B3-station-row.html').force_encoding('UTF-8').scan(/<td[^>]*>(.*?)<\/td>/m).flatten.map { |v| text(v) }
raise 'Wrong JMA station row' unless station_cells.length == 18 && station_cells[1] == 'B3'
msl = (Float(station_cells[5]) / 100.0).round(4)
analysis_years = harms.scan(/<li>\s*(長周期|短周期)（年）\s*([0-9-]+)\s*<\/li>/).to_h
jma_prov = provenance(%w[jma-B3-2026.html jma-B3-station-row.html], 'Current JMA 2026 B3 published table; deterministic existing adapter unit/phase conversions; consumer fixture, not an accuracy claim.')
jma_prov.merge!('owner' => 'jma', 'redistribution' => 'redistribute', 'jma_station_code' => 'B3', 'phase_reference_longitude_deg' => lon_ref.round(6),
               'analysis_years' => {'long_period' => analysis_years.fetch('長周期'), 'short_period' => analysis_years.fetch('短周期')},
               'source_constituents_not_published' => dropped)
jma_id = 'OTC-03cf7f34/jma/B3'
jma_set = {'set_id' => jma_id, 'source' => 'jma', 'source_type' => 'official', 'quantity' => 'water_level', 'source_record_id' => 'B3', 'source_version' => '2026',
           'convention_id' => CONVENTION, 'licence_id' => 'jma-pdl-1.0', 'qc_status' => 'ok', 'constituents' => jma_terms, 'provenance' => jma_prov,
           'record_span' => {'start' => '2011-01-01T00:00:00Z', 'end' => '2019-12-31T23:59:59Z'},
           'datum' => {'zero' => 'chart_datum', 'zero_name' => '潮位表基準面', 'chart_datum' => 'tide_table_datum', 'msl_offset_m' => msl,
                       'named' => {'tide_table_datum' => 0.0, 'msl' => msl}, 'basis' => {'tide_table_datum' => published('潮位表基準面'), 'msl' => published('MSL')}}}
jma_record = source_record('jma', 'B3', jma_id, %w[jma-B3-2026.html jma-B3-station-row.html], inventory_sha,
                           'JMA 2026 Otaru B3 table; full 60 original rows retained in sources/jma-B3-2026.html. Analysis stated as 2011-19; record_span bounds those calendar years and does not assert exact sampling instants. PDL 1.0 applies to JMA-owned content only. Edited by OpenTideConstants.', 'jma-pdl-1.0')
jma_record['source_version'] = '2026'
jma_record['original_metadata'] = {'source_url' => 'https://www.data.jma.go.jp/kaiyou/db/tide/suisan/harms60.php?stn=B3&year=2026&tyear=2026', 'table_year' => 2026, 'analysis_years' => '2011-19', 'name' => station_cells[2]}
jma_station = {'station_id' => 'OTC-03cf7f34', 'status' => 'active', 'name' => 'Otaru (小樽)', 'country' => 'JPN', 'lat' => degree_minute(station_cells[3]).round(6),
               'lon' => degree_minute(station_cells[4]).round(6), 'timezone' => 'Asia/Tokyo', 'type' => 'reference',
               'recommended_set_id' => jma_id, 'constant_sets' => [jma_set], 'source_records' => [jma_record]}

noaa_station = json('noaa-9414290-station.json').fetch('stations').fetch(0)
datums = json('noaa-9414290-datums.json')
level_values = datums.fetch('datums').to_h { |r| [r.fetch('name'), r.fetch('value')] }
epoch = {'name' => 'NTDE 1983-2001', 'start' => '1983-01-01', 'end' => '2001-12-31'}
tidal_names = %w[MHHW MHW DTL MTL MSL MLW MLLW]
geodetic_names = %w[STND NAVD88 GUVD04 NMVD03 PRVD02 VIVD09]
named, basis = {}, {}
level_values.each do |name, value|
    next unless tidal_names.include?(name) || geodetic_names.include?(name)
    named[name.downcase] = (value - level_values.fetch('MLLW')).round(6)
    basis[name.downcase] = published(name, epoch: tidal_names.include?(name) ? epoch : nil)
end
%w[LAT HAT].each do |name|
    next unless datums.key?(name)
    named[name.downcase] = (datums.fetch(name) - level_values.fetch('MLLW')).round(6)
    basis[name.downcase] = published(name)
end
noaa_datum = {'zero' => 'chart_datum', 'zero_name' => 'MLLW', 'chart_datum' => 'mllw', 'msl_offset_m' => named.fetch('msl'), 'named' => named, 'basis' => basis}
noaa_terms = json('noaa-9414290-harcon.json').fetch('HarmonicConstituents').map do |term|
    {'name' => term.fetch('name'), 'speed_deg_per_hour' => speed.call(term.fetch('name')), 'amplitude_m' => term.fetch('amplitude').to_f, 'phase_deg' => term.fetch('phase_GMT').to_f % 360.0}
end
tide_id = 'OTC-FIXTURE-NOAA9414290/noaa'
tide_set = {'set_id' => tide_id, 'source' => 'noaa', 'source_type' => 'official', 'quantity' => 'water_level', 'source_record_id' => '9414290', 'source_version' => '20261114',
            'convention_id' => CONVENTION, 'licence_id' => 'noaa-public-domain', 'qc_status' => 'ok', 'constituents' => noaa_terms, 'datum' => noaa_datum,
            'provenance' => provenance(%w[noaa-9414290-harcon.json noaa-9414290-datums.json noaa-9414290-station.json], 'Current NOAA published table; canonical public astronomy speeds; not official NOAA material.')}
control = json('cc0-no-constants-control.json')
control['set_id'] = 'OTC-FIXTURE-NOAA9414290/consumer-test-control'
control['source'] = 'consumer-test-control'
control['source_record_id'] = 'cc0-empty-control'
control['licence_id'] = 'cc0-consumer-control'
control['convention_id'] = CONVENTION
control['provenance'] = provenance(['cc0-no-constants-control.json'], 'Synthetic EMPTY metadata control reused from the accepted CC0 conformance fixture; no agency record was fitted, rejected, or found unusable. All control dates, hours and issue values are fictional test metadata.')
control['qc_flags'].each { |flag| flag['reason'] = 'Synthetic consumer test control only: ' + flag.fetch('reason') }
control['record_issues'].each { |issue| issue['reason'] = 'Synthetic consumer test control only: ' + issue.fetch('reason') }
tide_record = source_record('noaa', '9414290', tide_id, %w[noaa-9414290-harcon.json noaa-9414290-datums.json noaa-9414290-station.json], inventory_sha, 'NOAA San Francisco current-published metric harmonics and station datums. The separate empty set is a synthetic consumer-control, not an agency finding.', 'noaa-public-domain')
tide_record['original_metadata'] = {'source_url' => 'https://api.tidesandcurrents.noaa.gov/mdapi/prod/webapi/stations/9414290/harcon.json?units=metric', 'noaa_station_id' => '9414290'}
tide = {'station_id' => 'OTC-FIXTURE-NOAA9414290', 'status' => 'active', 'name' => noaa_station.fetch('name'), 'country' => 'USA', 'lat' => noaa_station.fetch('lat'), 'lon' => noaa_station.fetch('lng'),
        'timezone' => 'America/Los_Angeles', 'type' => 'reference', 'aliases' => {'noaa' => '9414290'}, 'recommended_set_id' => tide_id, 'constant_sets' => [tide_set, control], 'source_records' => [tide_record]}

current_station = json('noaa-ACT1616-station.json').fetch('stations').fetch(0)
current_rows = json('noaa-ACT1616-bin1-harcon.json').fetch('HarmonicConstituents').sort_by { |row| row.fetch('constNum') }
first = current_rows.fetch(0)
current_terms = current_rows.map do |term|
    {'name' => term.fetch('constituentName'), 'source_name' => term.fetch('constituentName'), 'speed_deg_per_hour' => speed.call(term.fetch('constituentName')),
     'major_amplitude_ms' => (term.fetch('majorAmplitude').to_f / 100.0).round(6), 'major_phase_deg' => term.fetch('majorPhaseGMT').to_f % 360.0,
     'minor_amplitude_ms' => (term.fetch('minorAmplitude').to_f / 100.0).round(6), 'minor_phase_deg' => term.fetch('minorPhaseGMT').to_f % 360.0}
end
bin = {'bin' => current_station.fetch('currbin'), 'depth_m' => current_station.fetch('depth'), 'depth_type' => {'S' => 'below_surface', 'B' => 'below_chart_datum', 'U' => 'unknown'}.fetch(current_station.fetch('depthType')),
       'azimuth_deg' => first.fetch('azi').to_f % 360.0, 'mean_major_ms' => (first.fetch('majorMeanSpeed').to_f / 100.0).round(6), 'mean_minor_ms' => (first.fetch('minorMeanSpeed').to_f / 100.0).round(6), 'constituents' => current_terms}
current_id = 'OTC-FIXTURE-ACT1616/noaa-currents'
current_set = {'set_id' => current_id, 'source' => 'noaa-currents', 'source_type' => 'official', 'quantity' => 'current', 'source_record_id' => 'ACT1616', 'source_version' => '20261114',
               'convention_id' => CONVENTION, 'licence_id' => 'noaa-public-domain', 'qc_status' => 'ok', 'constituents' => [], 'current_bins' => [bin],
               'provenance' => provenance(%w[noaa-ACT1616-bin1-harcon.json noaa-ACT1616-station.json], 'NOAA ACT1616 published bin 1 current harmonics; existing adapter cm/s to m/s, GMT phases and canonical public speeds; not official NOAA material.')}
current_record = source_record('noaa-currents', 'ACT1616', current_id, %w[noaa-ACT1616-bin1-harcon.json noaa-ACT1616-station.json], inventory_sha, 'NOAA ACT1616 bin 1 actual public current harmonic table; all original table rows retained in sources.', 'noaa-public-domain')
current_record['original_metadata'] = {'source_url' => 'https://api.tidesandcurrents.noaa.gov/mdapi/prod/webapi/stations/ACT1616/harcon.json?bin=1&units=metric', 'noaa_station_id' => 'ACT1616', 'bin' => 1}
current = {'station_id' => 'OTC-FIXTURE-ACT1616', 'status' => 'active', 'name' => current_station.fetch('name'), 'country' => 'USA', 'lat' => current_station.fetch('lat'), 'lon' => current_station.fetch('lng'),
           'timezone' => 'America/New_York', 'type' => 'reference', 'aliases' => {'noaa' => 'ACT1616'}, 'default_current_bin' => 1, 'recommended_set_id' => current_id, 'constant_sets' => [current_set], 'source_records' => [current_record]}

names = (jma_terms + noaa_terms + current_terms).map { |row| row.fetch('name') }.uniq.sort
astro_rows = names.to_h do |name|
    row = public_astro.fetch('constituents').fetch(resolve.call(name))
    raise "Wrong annual array length #{name}" unless row.fetch('f').length == 53 && row.fetch('v0u').length == 53
    [name, {'speed_deg_per_hour' => row.fetch('speed'), 'v0u_deg' => row.fetch('v0u'), 'f' => row.fetch('f')}]
end
table_sha = sha('congen-1969-2021.tcd')
release = {
    'format_version' => '1.0',
    'release' => {'datestamp' => '20261114', 'created' => '2026-11-14T00:00:00Z', 'source_versions' => {'jma' => '2026', 'noaa' => '20261114', 'noaa-currents' => '20261114', 'consumer-test-control' => '20991231'}, 'min_reader_version' => '1.0', 'fit_min_good_hours' => 360, 'concept_doi' => nil},
    'conventions' => [{'convention_id' => CONVENTION, 'phase_reference' => 'greenwich_utc', 'v0_model' => 'schureman_tcd', 'nodal_handling' => 'f_u_at_prediction', 'constituent_table_version' => TABLE_VERSION, 'tables_sha256' => table_sha, 'astro_table_id' => TABLE_ID}],
    'constituents' => names.map { |name| {'name' => name, 'speed_deg_per_hour' => speed.call(name), 'constituent_table_version' => TABLE_VERSION} },
    'astro_tables' => [{'astro_table_id' => TABLE_ID, 'v0_model' => 'schureman_tcd', 'tables_sha256' => table_sha, 'generator' => 'congen 1.7-r2 (XTide, David Flater), unchanged upstream catalog, after Schureman, Manual of Harmonic Analysis and Prediction of Tides, US C&GS Special Publication 98', 'first_year' => 1969, 'last_year' => 2021, 'constituents' => astro_rows}],
    'licences' => [
        {'licence_id' => 'jma-pdl-1.0', 'spdx' => 'LicenseRef-JMA-PDL-1.0', 'provider' => 'Japan Meteorological Agency', 'citation' => 'Japan Meteorological Agency, tide tables (潮位表) and harmonic constants, https://www.data.jma.go.jp/kaiyou/db/tide/suisan/', 'attribution' => JMA_ATTRIBUTION, 'url' => 'https://www.jma.go.jp/jma/en/copyright.html', 'commercial_use' => true},
        {'licence_id' => 'noaa-public-domain', 'spdx' => 'LicenseRef-PublicDomain-USGov', 'provider' => 'NOAA Center for Operational Oceanographic Products and Services (CO-OPS)', 'attribution' => NOAA_ATTRIBUTION, 'url' => 'https://tidesandcurrents.noaa.gov/disclaimers.html', 'commercial_use' => true},
        {'licence_id' => 'cc0-consumer-control', 'spdx' => 'CC0-1.0', 'provider' => 'OpenTideConstants conformance fixtures', 'attribution' => 'Existing synthetic EMPTY no_constants metadata control from conformance/fixtures/good/OTC_20991231.2.json; no agency measurements or analysis findings.', 'url' => 'https://creativecommons.org/publicdomain/zero/1.0/', 'commercial_use' => true}
    ],
    'stations' => [jma_station, tide, current]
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
