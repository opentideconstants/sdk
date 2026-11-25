require 'digest'
require 'json'
require 'open3'
require 'time'

root = File.expand_path('../../..', __dir__)
fixture = File.join(root, 'conformance/fixtures/predict/OTC_20991231.7.jsonl')
cases = JSON.parse(File.read(File.join(root, 'conformance/cases/predict-heights.json'))).fetch('cases')
step = cases.find { |item| item['id'] == 'predict-heights/basic' }.fetch('steps').first
unit_steps = %w[units-feet units-knots].map do |name|
    JSON.parse(File.read(File.join(root, "conformance/cases/#{name}.json"))).fetch('cases').first.fetch('steps').first
end
requests = [
    { 'op' => 'open', 'args' => { 'file' => fixture, 'mode' => 'stream' } },
    { 'op' => 'station', 'args' => { 'station_id' => 'OTC-P-0001' } },
    { 'op' => step.fetch('op'), 'args' => step.fetch('args') },
    { 'op' => 'to_local', 'args' => { 'tz' => 'Asia/Kolkata' } }
] + unit_steps.map { |unit| { 'op' => unit.fetch('op'), 'args' => unit.fetch('args') } } + [{ 'op' => 'close', 'args' => {} }]
stdout, stderr, status = Open3.capture3('ruby', 'conformance/runners/kotlin/run.rb', '--android', stdin_data: requests.map { |request| JSON.generate(request) }.join("\n") + "\n", chdir: root)
abort "Android runner exited #{status.exitstatus}: #{stderr}" unless status.success?
rows = stdout.lines.map { |line| JSON.parse(line) }
abort "expected eight replies, got #{rows.length}" unless rows.length == 8
hello = rows.first.fetch('hello')
abort 'not ART' unless hello['runtime'] == 'art' && hello['runner'] == 'kotlin-android'
abort 'local-time capability missing' unless %w[localtime_module localtime].all? { |feature| hello.fetch('features').include?(feature) }
abort 'prediction capability missing' unless %w[predict prediction_units].all? { |feature| hello.fetch('features').include?(feature) }
version = File.read(File.join(root, 'VERSION')).strip
jar = File.join(root, "kotlin/build/test-repository/org/opentideconstants/opentideconstants/#{version}/opentideconstants-#{version}.jar")
abort 'wrong SDK artifact' unless hello['sdk_sha256'] == Digest::SHA256.file(jar).hexdigest
abort 'open failed' unless rows[1]['ok']
abort 'station lookup failed' unless rows[2].dig('result', 'station', 'station_id') == 'OTC-P-0001'
abort "prediction failed: #{rows[3]}" unless rows[3]['ok']
actual = rows[3].dig('result', 'prediction', 'items')
expected = step.dig('expect', 'prediction', 'items')
abort 'prediction count mismatch' unless actual.length == expected.length
actual.zip(expected).each do |value, reference|
    abort 'prediction mismatch' unless value['time'] == reference['time'] && (value['height_m'] - reference['height_m']).abs < 0.000001
end
localized = rows[4].dig('result', 'prediction')
abort 'local-time conversion failed' unless rows[4]['ok'] && localized['tz'] == 'Asia/Kolkata'
first = localized.fetch('items').first
expected_local = Time.iso8601(expected.first.fetch('time')).getlocal('+05:30').iso8601
abort 'local-time value mismatch' unless first['local_time'] == expected_local && first['utc_offset_s'] == 19_800
unit_steps.each_with_index do |unit, index|
    reply = rows[index + 5]
    prediction = reply.dig('result', 'prediction')
    expected_prediction = unit.dig('expect', 'prediction')
    abort 'unit prediction failed' unless reply['ok'] && prediction['units'] == expected_prediction['units']
    observed = prediction.fetch('items').first
    reference = expected_prediction.fetch('items').first
    converted = index == 0 ? 'height' : 'speed'
    abort 'unit conversion mismatch' unless (observed.fetch(converted) - reference.fetch(converted)).abs < 0.00001
end
abort 'close failed' unless rows[7]['ok']
puts "PASS API 26 ART installed SDK: open, station, #{actual.length} reference prediction values, local time, units, and close"
