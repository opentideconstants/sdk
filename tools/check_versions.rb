#!/usr/bin/env ruby
# Read package declarations without requiring SDK toolchains or executing package code.
require 'json'
require 'optparse'
require 'open3'
require 'tmpdir'
require 'fileutils'

root = File.expand_path('..', __dir__)
options = {}
OptionParser.new do |parser|
    parser.on('--root PATH', 'Check an actual source copy') { |path| root = File.expand_path(path) }
    parser.on('--intended-tag TAG', 'Validate intended Swift/release vVERSION; never create it') { |tag| options[:tag] = tag }
    parser.on('--event NAME', 'Actual observed producer trigger; independent of mode') { |event| options[:event] = event }
    parser.on('--mode MODE', %w[pr full], 'Nonpublishing gate: pr or full') { |mode| options[:mode] = mode }
    parser.on('--subject SHA', 'Exact checked-out report subject') { |sha| options[:subject] = sha }
    parser.on('--reports PATH', 'Immutable producer artifacts') { |path| options[:reports] = File.expand_path(path) }
end.parse!
abort 'unexpected arguments' unless ARGV.empty?

errors = []
read = lambda do |relative|
    path = File.join(root, relative)
    unless File.file?(path)
        errors << "#{relative}: missing or not a regular file"
        next nil
    end
    begin
        text = File.read(path, encoding: 'UTF-8')
        raise ArgumentError, 'not valid UTF-8' unless text.valid_encoding?
        text
    rescue SystemCallError, ArgumentError => error
        errors << "#{relative}: #{error.message}"
        nil
    end
end
version_pattern = '(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)'
source = read.call('VERSION')
unless source && source.match?(/\A#{version_pattern}\n?\z/)
    warn((errors + ['VERSION: expected one MAJOR.MINOR.PATCH version']).join("\n"))
    exit 1
end
expected = source.chomp
if options[:tag] && options[:tag] != "v#{expected}"
    errors << "intended tag: expected v#{expected}, got #{options[:tag].inspect}"
end
if options[:mode]
    errors << 'gate: --event is required' unless options[:event].is_a?(String) && !options[:event].empty?
    errors << 'gate: --intended-tag is required' unless options[:tag]
    errors << 'gate: --subject must be an exact Git SHA' unless options[:subject]&.match?(/\A[0-9a-f]{40}\z/)
    head, _, status = Open3.capture3('git', '-C', root, 'rev-parse', 'HEAD')
    errors << 'gate: subject differs from checked-out HEAD' unless status.success? && head.strip == options[:subject]
    _, _, clean = Open3.capture3('git', '-C', root, 'diff', '--quiet', 'HEAD', '--')
    errors << 'gate: tracked source differs from HEAD' unless clean.success?
    errors << 'gate: --reports must be an existing directory' unless options[:reports] && File.directory?(options[:reports])
elsif options[:subject] || options[:reports] || options[:event]
    errors << 'gate: --subject/--reports/--event require --mode'
end
equal = lambda do |path, name, actual|
    errors << "#{path}: #{name} expected #{expected.inspect}, got #{actual.inspect}" unless actual == expected
end
declaration = lambda do |path, name, pattern, suffix|
    text = read.call(path)
    next unless text
    values = text.scan(pattern).flatten
    literal = values.one? && values.first.match(/\A(["'])(#{version_pattern})\1#{suffix}\z/)
    if literal
        equal.call(path, name, literal[2])
    else
        errors << "#{path}: #{name} must have exactly one literal MAJOR.MINOR.PATCH declaration"
    end
end

declaration.call('python/src/opentideconstants/_client.py', '__version__', /^\s*__version__\s*=\s*([^\n]*)$/, '\s*(?:#.*)?')
python_export = read.call('python/src/opentideconstants/__init__.py')
if python_export
    imported = python_export.scan(/^from\s+\._client\s+import\s+([^\n]+)/).flatten
    exports_version = imported.one? && imported.first.split(',').map(&:strip).include?('__version__')
    exports_version &&= !python_export.match?(/^\s*__version__\s*=/)
    errors << 'python/src/opentideconstants/__init__.py: __version__ export must come from ._client' unless exports_version
end
declaration.call('ruby/lib/opentideconstants/version.rb', 'VERSION', /^\s*VERSION\s*=\s*([^\n]*)$/, '(?:\.freeze)?\s*(?:#.*)?')
declaration.call('c/include/opentideconstants.h', 'OTC_VERSION', /^\s*#\s*define\s+OTC_VERSION\s+([^\n]*)$/, '\s*(?:/\*.*\*/)?')
header = read.call('c/include/opentideconstants.h')
if header
    %w[MAJOR MINOR PATCH].zip(expected.split('.')).each do |component, value|
        name = "OTC_VERSION_#{component}"
        declarations = header.scan(/^\s*#\s*define\s+#{name}\s+([^\n]*)$/).flatten
        errors << "c/include/opentideconstants.h: #{name} expected one literal #{value}" unless declarations == [value]
    end
end

resources = %w[
    python/supported-formats.json
    ruby/supported-formats.json
    js/supported-formats.json
    c/supported-formats.json
    swift/Sources/OpenTideConstants/Resources/supported-formats.json
]
(['js/package.json'] + resources).each do |path|
    text = read.call(path)
    next unless text
    begin
        data = JSON.parse(text)
        if data.is_a?(Hash)
            equal.call(path, 'version', data['version'])
        else
            errors << "#{path}: expected a JSON object with version"
        end
    rescue JSON::ParserError => error
        errors << "#{path}: invalid JSON (#{error.message})"
    end
end

if options[:mode] && errors.empty?
    require_relative '../conformance/tools/check_coverage'
    event = options.fetch(:event)
    runs_path = File.join(root, 'conformance/runs.json')
    begin
        runs = JSON.parse(File.read(runs_path)).fetch('runs')
        selected = RequirementSelection.select(runs, requirement: options.fetch(:mode), event: event)
        selected_ids = selected.map { |run| run.fetch('id') }
        # A producer workflow may upload full-platform artifacts. Only applicable
        # rows enter this gate; unknown/malformed reports still reach the checker.
        # Copies retain bytes and original metadata. Raw recordings remain inputs,
        # never report credit, and Coverage validates their producer/event binding.
        Dir.mktmpdir('otc-release-gate-') do |directory|
            Dir.glob(File.join(options.fetch(:reports), '**/*.json')).sort.each_with_index do |path, index|
                begin
                    report = JSON.parse(File.read(path))
                    id = report.is_a?(Hash) && report.dig('metadata', 'run_id')
                    known = runs.find { |run| run.fetch('id') == id }
                    next if known && !selected_ids.include?(id)
                rescue JSON::ParserError, TypeError
                    # Preserve invalid inputs for the authoritative checker.
                end
                destination = File.join(directory, index.to_s, File.basename(path))
                FileUtils.mkdir_p(File.dirname(destination))
                FileUtils.cp(path, destination)
            end
            problems, required, observed = Coverage.check(root: root, runs_path: runs_path,
                reports_path: directory, event: event, requirement: options.fetch(:mode), source_commit: options.fetch(:subject),
                python: ENV.fetch('PYTHON', 'python3'))
            errors.concat(problems)
            puts "release-gate: #{problems.empty? ? 'PASS' : 'FAIL'} (mode #{options[:mode]}; event #{event}; subject #{options[:subject]}; intended v#{expected}; #{required} required runs; #{observed} reports)"
            puts "required rows: #{selected_ids.join(',')}"
        end
    rescue KeyError, TypeError, ArgumentError, RuntimeError, JSON::ParserError, Psych::Exception, SystemCallError => error
        errors << "release-gate: #{error.message}"
    end
end

if errors.empty?
    puts "versions: PASS (VERSION #{expected}; Python/Ruby/JavaScript/C declarations and #{resources.length} packaged resources)"
else
    warn errors.join("\n")
    puts 'versions: FAIL'
end
exit(errors.empty? ? 0 : 1)
