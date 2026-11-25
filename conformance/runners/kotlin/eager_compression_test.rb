require 'json'
require 'open3'
require 'tmpdir'
require_relative '../../../ruby/test/support'

root = File.expand_path('../../..', __dir__)
fixture = File.join(root, 'conformance/fixtures/good')
failures = []
%w[latest 20991231].each do |selected|
    reference = TestSupport.file_server(fixture)
    kotlin = TestSupport.file_server(fixture)
    begin
        Dir.mktmpdir('otc-reference-') do |cache|
            client = OpenTideConstants.new(release: selected, base_url: reference.url, cache_dir: cache, mode: 'eager')
            client.close
        end
        reference_data = reference.requests.select { |path| path.end_with?('.json.gz') || path.match?(/OTC_\d+(?:\.\d+)?\.json\z/) }
        raise "reference did not select gzip: #{reference_data.inspect}" unless reference_data.length == 1 && reference_data.first.end_with?('.json.gz')
        puts "PASS reference #{selected} requested gzip"
        Dir.mktmpdir('otc-kotlin-') do |cache|
            request = { 'op' => 'open', 'args' => { 'release' => selected, 'base_url' => kotlin.url, 'cache_dir' => cache, 'mode' => 'eager' } }
            stdout, stderr, status = Open3.capture3('ruby', 'conformance/runners/kotlin/run.rb', '--installed',
                stdin_data: JSON.generate(request) + "\n", chdir: root)
            rows = stdout.lines.map { |line| JSON.parse(line) }
            raise "Kotlin runner failed: #{stderr}" unless status.success? && rows[1] && rows[1]['ok']
            paths = kotlin.requests.select { |path| path.end_with?('.json.gz') || path.match?(/OTC_\d+(?:\.\d+)?\.json\z/) }
            valid = paths.length == 1 && paths.first.end_with?('.json.gz')
            puts "#{valid ? 'PASS' : 'FAIL'} Kotlin #{selected} requested #{paths.map { |p| File.basename(p) }.join(', ')}"
            failures << selected unless valid
            stamp = rows[1].fetch('result').fetch('datestamp')
            marker = JSON.parse(File.read(File.join(cache, 'v1/releases', stamp, '.verified')))
            raise 'receipt does not contain exactly the decompressed JSON' unless marker.fetch('files').keys == ["OTC_#{stamp}.json"]
        end
    ensure
        reference.stop
        kotlin.stop
    end
end
abort "gzip parity failed for #{failures.join(', ')}" unless failures.empty?
