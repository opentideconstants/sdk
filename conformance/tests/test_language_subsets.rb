#!/usr/bin/env ruby
# Semantic controls use copies of the repository's actual selection metadata.
require 'fileutils'
require 'digest'
require 'json'
require 'open3'
require 'optparse'
require 'rbconfig'
require 'tmpdir'

root = File.expand_path('../..', __dir__)
OptionParser.new do |parser|
    parser.on('--root PATH', 'Use an actual integrated source copy') { |path| root = File.expand_path(path) }
end.parse!
abort 'unexpected arguments' unless ARGV.empty?
checker = File.expand_path('../tools/check_language_subsets.rb', __dir__)
failures = []

Dir.mktmpdir('otc-language-subsets-') do |copy|
    paths = %w[conformance/api.json conformance/driver.py conformance/expected-failures.json conformance/subsets-allowlist.json]
    paths += Dir.glob(File.join(root, 'conformance/cases/*.json')).map { |path| path.delete_prefix(root + '/') }
    paths += %w[cross python ruby typescript c].map { |name| ".github/workflows/#{name}.yml" }
    paths.each do |relative|
        destination = File.join(copy, relative)
        FileUtils.mkdir_p(File.dirname(destination))
        FileUtils.cp(File.join(root, relative), destination) if File.file?(File.join(root, relative))
    end
    run = lambda { Open3.capture3(RbConfig.ruby, checker, '--root', copy) }
    baseline = run.call
    unless File.file?(checker)
        warn "FAIL: actual subset CLI is absent\n#{baseline[1]}exit=#{baseline[2].exitstatus}"
        exit 1
    end

    controls = [
        ['unallowlisted runners', 'conformance/cases/bbox.json', 'unclassified subset: conformance/cases/bbox.json#bbox/rectangle/runners', lambda do |text|
            data = JSON.parse(text)
            data.fetch('cases').first.fetch('runners').delete('ruby')
            JSON.generate(data)
        end],
        ['extra C omission', 'conformance/api.json', 'C omission outside frozen inventory: api/objects/Client/members/open', lambda do |text|
            data = JSON.parse(text)
            data.fetch('objects').fetch('Client').fetch('members').first.fetch('languages').delete('c')
            JSON.generate(data)
        end],
        ['nonempty manifest exit', 'conformance/api.json', 'pending_port', lambda do |text|
            data = JSON.parse(text)
            data.fetch('pending_port').fetch('ruby').fetch('members') << 'Release.heights'
            JSON.generate(data)
        end],
        ['nonempty driver exit', 'conformance/driver.py', 'PENDING_FEATURES', lambda do |text|
            text.sub('PENDING_FEATURES = {}', 'PENDING_FEATURES = {"ruby": ["predict"]}')
        end],
        ['expected failure exit', 'conformance/expected-failures.json', 'expected-failures', lambda do |text|
            data = JSON.parse(text)
            data.fetch('entries') << { 'case' => 'bbox/rectangle', 'runners' => ['ruby'], 'package' => 'ruby', 'reason' => 'control' }
            JSON.generate(data)
        end],
        ['workflow subset', '.github/workflows/c.yml', 'unclassified subset: .github/workflows/c.yml', lambda do |text|
            text.sub('--all-steps --no-expected-failures', "--only 'bbox/' --all-steps --no-expected-failures")
        end],
        ['future Kotlin counterpart', 'conformance/cases/predict-heights-fractional.json', 'future runner', lambda do |text|
            data = JSON.parse(text)
            data.fetch('cases').each { |item| item.fetch('runners', []).delete('kotlin') }
            JSON.generate(data)
        end],
        ['frozen C inventory growth', 'conformance/subsets-allowlist.json', 'C omission inventory must freeze exactly54', lambda do |text|
            data = JSON.parse(text)
            data.fetch('frozen_c_omissions').fetch('identities') << 'api/objects/Client/members/open'
            JSON.generate(data)
        end],
        ['frozen C identity replacement', 'conformance/subsets-allowlist.json', 'C omission frozen identities changed', lambda do |text|
            data = JSON.parse(text)
            frozen = data.fetch('frozen_c_omissions')
            frozen.fetch('identities')[0] = 'api/objects/Client/members/open'
            frozen['identities_sha256'] = Digest::SHA256.hexdigest(frozen.fetch('identities').sort.join("\n") + "\n")
            JSON.generate(data)
        end]
    ]
    # Locate the real fractional case by identity, rather than assume its filename.
    fractional = paths.grep(%r{conformance/cases/}).find do |relative|
        data = JSON.parse(File.read(File.join(copy, relative)))
        data.fetch('cases').any? { |item| item.fetch('id') == 'predict-heights/fractional-instants' }
    end
    controls.find { |control| control.first == 'future Kotlin counterpart' }[1] = fractional
    controls.each do |name, relative, message, mutation|
        path = File.join(copy, relative)
        original = File.binread(path)
        begin
            changed = mutation.call(original)
            raise "#{name}: mutation did not change actual source" if changed == original
            File.binwrite(path, changed)
            stdout, stderr, status = run.call
            baseline_output = baseline[0] + baseline[1]
            if baseline_output.include?(message)
                failures << "#{name}: control diagnostic is already present before mutation"
            elsif status.success? || !(stdout + stderr).include?(message)
                failures << "#{name}: expected rejection containing #{message.inspect}; got exit=#{status.exitstatus}\n#{stdout}#{stderr}"
            else
                puts "PASS: #{name} rejected (exit=#{status.exitstatus})"
            end
        ensure
            File.binwrite(path, original)
        end
        restored = run.call
        unless restored[0] == baseline[0] && restored[1] == baseline[1] && restored[2].exitstatus == baseline[2].exitstatus
            failures << "#{name}: restoring actual source did not restore the baseline result"
        end
    end
    if baseline[2].success?
        puts 'PASS: restored actual source subset gate'
    else
        failures << "actual source integration gate: exit=#{baseline[2].exitstatus}\n#{baseline[0]}#{baseline[1]}"
    end
end

warn failures.join("\n") unless failures.empty?
puts "language subset controls: #{failures.empty? ? 'PASS' : 'FAIL'}"
exit(failures.empty? ? 0 : 1)
