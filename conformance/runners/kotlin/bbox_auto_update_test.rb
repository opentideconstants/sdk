require 'json'
require 'open3'
require 'rbconfig'
require 'tmpdir'
require_relative '../../../ruby/test/support'

root = File.expand_path('../../..', __dir__)
fixture = File.join(root, 'conformance/fixtures/good')
index = JSON.parse(File.binread(File.join(fixture, 'OTC_index.json')))
old_pointer = JSON.generate(index.fetch('releases').find { |row| row.fetch('datestamp') == '20991231' })
new_pointer = File.binread(File.join(fixture, 'OTC_latest-f1.json'))
phase = :old
server = TestSupport.file_server(fixture, 'OTC_latest-f1.json' => ->(_) { [200, {}, phase == :old ? old_pointer : new_pointer] })

begin
    Dir.mktmpdir('otc-bbox-auto') do |tmp|
        env = { 'HOME' => tmp, '_JAVA_OPTIONS' => '-Duser.home=' + tmp }
        Open3.popen3(env, RbConfig.ruby, File.join(root, 'conformance/runners/kotlin/run.rb'), chdir: root) do |input, output, error, process|
            hello = JSON.parse(output.gets)
            abort 'missing Kotlin hello' unless hello.dig('hello', 'runner') == 'kotlin'
            request = lambda do |op, args = {}, target = nil|
                payload = { 'op' => op, 'args' => args }
                payload['on'] = target if target
                input.puts(JSON.generate(payload))
                input.flush
                line = output.gets || abort('runner closed early')
                reply = JSON.parse(line)
                puts JSON.generate({ 'request' => payload, 'reply' => reply })
                abort "#{op} failed" unless reply['ok']
                reply.fetch('result')
            end
            opened = request.call('open', { 'base_url' => server.url, 'cache_dir' => File.join(tmp, 'cache'), 'auto_update' => true, 'update_interval' => 1.0 })
            abort 'wrong old release' unless opened['datestamp'] == '20991231'
            request.call('hold_release', { 'name' => 'old' })
            phase = :new
            sleep 1.3
            bounds = { 'south' => 51.99, 'west' => 1.69, 'north' => 52.01, 'east' => 1.71 }
            held_before = request.call('bbox', bounds, 'old')
            abort 'held release bbox changed' unless held_before['station_ids'] == ['OTC-T-0021']
            before = request.call('release_metadata')
            abort 'held bbox triggered update' unless before['datestamp'] == '20991231'
            current = request.call('bbox', bounds)
            metadata = request.call('release_metadata')
            held_after = request.call('bbox', bounds, 'old')
            abort 'current bbox did not trigger update' unless current['station_ids'] == [] && metadata['datestamp'] == '20991231.2'
            abort 'held release did not retain old bbox' unless held_after['station_ids'] == ['OTC-T-0021']
            input.close
            stderr = error.read
            status = process.value
            abort "runner exited #{status.exitstatus}: #{stderr}" unless status.success?
            puts 'PASS current bbox triggers due update; held bbox remains on old release'
        end
    end
ensure
    server.stop
end
