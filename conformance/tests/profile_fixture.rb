require 'json'
require 'opentideconstants'
path = File.expand_path('conformance/fixtures/profile/OTC_20991231.7.json')
document = JSON.parse(File.read(path))
original = JSON.parse(File.read('conformance/fixtures/predict/OTC_20991231.7.json'))
station = document.fetch('stations').find { |row| row.fetch('station_id') == 'OTC-P-0001' }
set_id = station.fetch('recommended_set_id')
raise 'set missing from station' unless station.fetch('constant_sets').any? { |set| set.fetch('set_id') == set_id }
raise 'wrong profile names' unless station.fetch('prediction_profiles').keys.sort == %w[observed-best official]
station.fetch('prediction_profiles').each_value do |binding|
    raise 'invalid generic binding' unless binding == { 'set_id' => set_id, 'selection_status' => 'unmeasured', 'selection_evidence' => nil }
end
copy = Marshal.load(Marshal.dump(document))
copy.fetch('stations').find { |row| row.fetch('station_id') == 'OTC-P-0001' }.delete('prediction_profiles')
raise 'fixture differs from base outside the binding' unless copy == original
client = OpenTideConstants.new(file: path, mode: :eager)
[client, client.release].each do |surface|
    time = Time.utc(2027, 1, 1)
    result = surface.heights_at('OTC-P-0001', [time], set_id: set_id)
    raise 'wrong set' unless result.set_id == set_id
    [nil, 'official', 'observed-best', 'invalid'].each do |profile|
        begin
            surface.heights_at('OTC-P-0001', [time], profile: profile)
            raise 'expected rejection'
        rescue OpenTideConstants::Error => error
            expected = profile == 'invalid' ? 'invalid_argument' : 'unsupported'
            raise "wrong error #{error.code}" unless error.code == expected
        end
    end
end
client.close
puts "PASS: generic bound fixture on client and release; explicit annual set retained, known/default unsupported, unknown invalid_argument"
