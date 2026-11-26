require 'json'
require 'open3'
require 'tmpdir'
require_relative '../../../ruby/test/support'

root = File.expand_path('../../..', __dir__)
fixture = File.join(root, 'conformance/fixtures/good')
server = TestSupport.file_server(fixture)
begin
    Dir.mktmpdir('otc-file-options-') do |directory|
        reference_cache = File.join(directory, 'reference-cache')
        reference_out = File.join(directory, 'reference-out')
        client = OpenTideConstants.new(file: File.join(fixture, 'OTC_20991231.2.jsonl'),
            base_url: server.url, cache_dir: reference_cache)
        client.download('20991231', to: reference_out)
        client.close
        raise 'reference download missing' unless File.file?(File.join(reference_out, 'OTC_20991231.jsonl'))
        puts 'PASS reference file client downloads using supplied base URL'

        cache = File.join(directory, 'kotlin-cache')
        destination = File.join(directory, 'kotlin-out')
        requests = [
            { 'op' => 'open', 'args' => { 'file' => File.join(fixture, 'OTC_20991231.2.jsonl'), 'base_url' => server.url, 'cache_dir' => cache } },
            { 'op' => 'download', 'args' => { 'release' => '20991231', 'to' => destination } }
        ]
        env = { 'OPENTIDECONSTANTS_CACHE_DIR' => cache, 'OPENTIDECONSTANTS_OFFLINE' => nil }
        stdout, stderr, status = Open3.capture3(env, 'ruby', 'conformance/runners/kotlin/run.rb', '--installed',
            stdin_data: requests.map { |r| JSON.generate(r) }.join("\n") + "\n", chdir: root)
        rows = stdout.lines.map { |line| JSON.parse(line) }
        raise "runner failed: #{stderr}" unless status.success? && rows.length == 3
        unless rows[1]['ok'] && rows[2]['ok'] && File.file?(File.join(destination, 'OTC_20991231.jsonl'))
            warn "FAIL Kotlin file client: #{rows[1]['error'] || rows[2]['error']}"
            exit 1
        end
        puts 'PASS Kotlin file client downloads using supplied base URL'
    end
ensure
    server.stop
end
