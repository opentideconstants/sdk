#!/usr/bin/env ruby
# Exercise the real gate against copies of this checkout's package declarations.
require 'fileutils'
require 'json'
require 'open3'
require 'optparse'
require 'rbconfig'
require 'tmpdir'

root = File.expand_path('../..', __dir__)
OptionParser.new do |parser|
    parser.on('--root PATH', 'Check an actual integrated source copy') { |path| root = File.expand_path(path) }
end.parse!
abort 'unexpected arguments' unless ARGV.empty?
checker = File.expand_path('../../tools/check_versions.rb', __dir__)
paths = %w[
    VERSION
    python/src/opentideconstants/_client.py
    python/src/opentideconstants/__init__.py
    ruby/lib/opentideconstants/version.rb
    js/package.json
    c/include/opentideconstants.h
    python/supported-formats.json
    ruby/supported-formats.json
    js/supported-formats.json
    c/supported-formats.json
    swift/Sources/OpenTideConstants/Resources/supported-formats.json
]
failures = []
run = lambda do |source|
    command = [RbConfig.ruby, checker, '--root', source]
    stdout, stderr, status = Open3.capture3(*command)
    puts "$ ruby tools/check_versions.rb --root SOURCE_COPY\nstdout:\n#{stdout}stderr:\n#{stderr}exit=#{status.exitstatus}"
    [stdout, stderr, status]
end

baseline = run.call(root)
unless baseline[2].success?
    warn 'FAIL: actual source version gate must pass before mutation controls'
    exit 1
end

Dir.mktmpdir('.version-controls-', root) do |copy|
    paths.each do |relative|
        destination = File.join(copy, relative)
        FileUtils.mkdir_p(File.dirname(destination))
        FileUtils.cp(File.join(root, relative), destination)
    end
    expected = File.read(File.join(copy, 'VERSION')).strip
    different = expected == '99.0.0' ? '98.0.0' : '99.0.0'
    controls = [
        ['Python package declaration', paths[1], '__version__', lambda { |text| text.sub(/^__version__ = [^\n]+/, "__version__ = #{different.inspect}") }],
        ['Python package export', paths[2], '__version__ export', lambda { |text| text.sub('OpenTideConstants, __version__', 'OpenTideConstants') }],
        ['Ruby package declaration', paths[3], 'VERSION', lambda { |text| text.sub(/VERSION = [^\n]+/, "VERSION = #{different.inspect}.freeze") }],
        ['JavaScript package declaration', paths[4], 'version', lambda do |text|
            data = JSON.parse(text)
            data['version'] = different
            JSON.generate(data)
        end],
        ['C package declaration', paths[5], 'OTC_VERSION', lambda { |text| text.sub(/^#define OTC_VERSION .+$/, "#define OTC_VERSION #{different.inspect}") }],
        ['C numeric component', paths[5], 'OTC_VERSION_MINOR', lambda { |text| text.sub(/^#define OTC_VERSION_MINOR .+$/, '#define OTC_VERSION_MINOR 99') }],
        ['root version', 'VERSION', 'VERSION', lambda { |_text| "#{different}\n" }],
        ['malformed root version', 'VERSION', 'MAJOR.MINOR.PATCH', lambda { |_text| "01.0.0\n" }],
        ['duplicate Python declaration', paths[1], '__version__', lambda { |text| text + "\n__version__ = #{expected.inspect}\n" }],
        ['unreadable Ruby declaration', paths[3], 'VERSION', lambda { |text| text.sub(/VERSION = [^\n]+/, 'VERSION = compute_version') }],
        ['malformed package JSON', paths[4], 'js/package.json', lambda { |_text| "{\n" }]
    ]
    paths.grep(/supported-formats\.json$/).each do |relative|
        controls << ["#{relative} version", relative, relative, lambda do |text|
            data = JSON.parse(text)
            data['version'] = different
            JSON.generate(data)
        end]
        controls << ["#{relative} missing version", relative, relative, lambda do |text|
            data = JSON.parse(text)
            data.delete('version')
            JSON.generate(data)
        end]
    end
    controls.each do |name, relative, diagnostic, mutation|
        path = File.join(copy, relative)
        original = File.binread(path)
        begin
            changed = mutation.call(original)
            raise "#{name}: mutation did not change actual source" if changed == original
            File.binwrite(path, changed)
            puts "CONTROL: #{name}"
            stdout, stderr, status = run.call(copy)
            if status.success? || !(stdout + stderr).include?(diagnostic)
                failures << "#{name}: expected rejection naming #{diagnostic.inspect}"
            end
        ensure
            File.binwrite(path, original)
        end
        restored = run.call(copy)
        unless restored[2].success? && restored[0] == baseline[0] && restored[1] == baseline[1]
            failures << "#{name}: exact byte restoration did not restore PASS"
        end
    end
    paths.each do |relative|
        path = File.join(copy, relative)
        original = File.binread(path)
        begin
            File.unlink(path)
            puts "CONTROL: missing #{relative}"
            stdout, stderr, status = run.call(copy)
            if status.success? || !(stdout + stderr).include?(relative)
                failures << "missing #{relative}: expected rejection naming path"
            end
        ensure
            File.binwrite(path, original)
        end
        restored = run.call(copy)
        failures << "missing #{relative}: restoration failed" unless restored[2].success?
    end
    paths.each do |relative|
        failures << "#{relative}: control changed original source bytes" unless File.binread(File.join(copy, relative)) == File.binread(File.join(root, relative))
    end
end
# An explicit observed trigger is required; mode may only choose requirements.
Dir.mktmpdir('otc-gate-event-') do |reports|
    subject = Open3.capture3('git', '-C', root, 'rev-parse', 'HEAD').first.strip
    command = [RbConfig.ruby, checker, '--root', root, '--mode', 'full', '--subject', subject,
        '--intended-tag', "v#{File.read(File.join(root, 'VERSION')).strip}", '--reports', reports]
    _stdout, stderr, status = Open3.capture3(*command)
    failures << 'full mode must require explicit observed --event' if status.success? || !stderr.include?('gate: --event is required')
end
warn failures.join("\n") unless failures.empty?
puts "version controls: #{failures.empty? ? 'PASS' : 'FAIL'}"
exit(failures.empty? ? 0 : 1)
