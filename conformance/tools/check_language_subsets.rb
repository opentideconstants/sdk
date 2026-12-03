#!/usr/bin/env ruby
# Selection metadata only: this gate does not run SDKs or validate scientific values.
require 'json'
require 'digest'
require 'optparse'
require 'yaml'

module LanguageSubsets
    CATEGORIES = %w[platform platform-windows c-scope build-variant harness pending-port].freeze
    LANGUAGES = %w[c python ruby swift typescript].freeze
    DRIVER_ASSIGNMENTS = %w[FEATURES LANG_FEATURES PREDICT_FEATURES IMPLIED RED_RUNNERS WINDOWS_OPEN_FILE_DELETES WINDOWS_CASE_SENSITIVE_ENV _C XF_RUNNERS CROSS_NAMES VARIANTS].freeze
    WORKFLOWS = %w[cross python ruby typescript c].freeze
    # Digest of the sorted canonical identity list, one identity per line plus a final newline.
    FROZEN_C_OMISSIONS_SHA256 = '700b693dd61fb80e8b988bed770c3b4955e611e1a67fff73649e48abb86fa1c1'.freeze

    def self.read_json(root, relative)
        JSON.parse(File.read(File.join(root, relative)))
    end

    def self.walk(value, path, &block)
        yield(value, path)
        case value
        when Hash
            value.each { |key, child| walk(child, "#{path}/#{key}", &block) }
        when Array
            value.each_with_index do |child, index|
                identity = child.is_a?(Hash) ? child.fetch('name', child.fetch('code', index)) : index
                walk(child, "#{path}/#{identity}", &block)
            end
        end
    end

    # Keep Python declarative source as text: never eval or execute the driver.
    # A continued assignment has an indented continuation or a closing delimiter.
    def self.assignment(source, name)
        lines = source.lines
        starts = lines.each_index.select { |index| lines[index].match?(/^#{Regexp.escape(name)}\s*=/) }
        raise "driver.py: expected exactly one #{name} assignment" unless starts.length == 1
        first = starts.first
        selected = [lines[first]]
        index = first + 1
        while index < lines.length && lines[index].match?(/^(?:[ \t]+\S|[\]}])/)
            selected << lines[index]
            index += 1
        end
        selected.join.strip
    end

    def self.profiles(source)
        lists = {}
        %w[FEATURES LANG_FEATURES PREDICT_FEATURES _C].each do |name|
            expression = assignment(source, name).split('=', 2).last
            lists[name] = JSON.parse(expression)
        end
        profile_source = assignment(source, 'PROFILES')
        rows = {}
        profile_source.lines[1...-1].each do |line|
            match = line.match(/^\s*"([a-z-]+)":\s*(.*?),?\s*$/)
            raise "unsupported profile declaration: #{line.strip}" unless match
            name, expression = match.captures
            raise "duplicate profile #{name}" if rows.key?(name)
            rows[name] = expression.delete_suffix(',').split(/\s*\+\s*/).flat_map do |term|
                if term.start_with?('[')
                    JSON.parse(term)
                elsif term.match?(/\Alist\(\w+\)\z/)
                    lists.fetch(term[5...-1])
                else
                    lists.fetch(term)
                end
            end
            raise "#{name}: unknown or repeated profile feature" unless (rows[name] - lists.fetch('FEATURES')).empty? && rows[name].uniq == rows[name]
        end
        rows
    end

    def self.inventory(root)
        rows = {}
        add = lambda do |surface, value|
            raise "duplicate selection identity: #{surface}" if rows.key?(surface)
            rows[surface] = value
        end
        api = read_json(root, 'conformance/api.json')
        walk(api, 'api') do |value, path|
            next unless value.is_a?(Hash)
            if value.key?('languages')
                languages = value.fetch('languages')
                raise "#{path}: invalid languages" unless languages.is_a?(Array) && languages.all? { |item| LANGUAGES.include?(item) } && languages.uniq == languages
                add.call("#{path}/languages", languages.sort) unless languages.sort == LANGUAGES
            end
            value.each do |key, child|
                add.call("#{path}/#{key}", child) if key.end_with?('_only')
                next unless key == 'note' && child.is_a?(String)
                if child.match?(/\b(?:C|Ruby|Python|Swift|TypeScript|Node|browser|SDKs?|languages?|deferred|only)\b|not yet/i)
                    add.call("#{path}/note", child)
                end
            end
        end
        cases = Dir.glob(File.join(root, 'conformance/cases/*.json')).sort
        raise 'no actual conformance case files' if cases.empty?
        identities = []
        cases.each do |filename|
            relative = filename.delete_prefix(root + '/')
            data = JSON.parse(File.read(filename))
            data.fetch('cases').each do |item|
                id = item.fetch('id')
                raise "duplicate case identity: #{id}" if identities.include?(id)
                identities << id
                walk(item, "#{relative}##{id}") do |value, path|
                    next unless value.is_a?(Hash)
                    %w[languages runners requires expect_if_missing].each do |key|
                        next unless value.key?(key)
                        selected = value.fetch(key)
                        if key == 'expect_if_missing'
                            # Only feature names select a different expectation; leave values to the driver.
                            selected = selected.keys.sort
                        else
                            raise "#{path}/#{key}: expected unique strings" unless selected.is_a?(Array) && selected.all? { |name| name.is_a?(String) } && selected.uniq == selected
                            selected = selected.sort
                        end
                        add.call("#{path}/#{key}", selected)
                    end
                end
            end
        end
        driver = File.read(File.join(root, 'conformance/driver.py'))
        DRIVER_ASSIGNMENTS.each { |name| add.call("driver/#{name}", assignment(driver, name)) }
        profile_features = profiles(driver)
        add.call('driver/profile_names', profile_features.keys.sort)
        features = JSON.parse(assignment(driver, 'FEATURES').split('=', 2).last)
        profile_features.each do |name, claimed|
            (features - claimed).sort.each { |feature| add.call("driver/profile/#{name}/missing/#{feature}", feature) }
        end
        windows = driver.match(/^def windows_skip\(.*?^    return None\n/m)
        raise 'driver.py: windows_skip declaration not found' unless windows
        add.call('driver/windows_skip', windows[0])
        %w[runner_skips expand_cross].each do |name|
            function = driver.match(/^def #{name}\(.*?(?=^\S|\z)/m)
            raise "driver.py: #{name} declaration not found" unless function
            add.call("driver/#{name}", function[0])
        end
        WORKFLOWS.each do |name|
            relative = ".github/workflows/#{name}.yml"
            data = YAML.safe_load(File.read(File.join(root, relative)))
            data.fetch('jobs').each do |job, body|
                %w[runs-on strategy if].each do |key|
                    add.call("#{relative}/jobs/#{job}/#{key}", body.fetch(key)) if body.key?(key)
                end
                body.fetch('steps', []).each_with_index do |step, index|
                    next unless step.fetch('run', '').include?('conformance/driver.py')
                    add.call("#{relative}/jobs/#{job}/steps/#{index}/run", step.fetch('run'))
                    add.call("#{relative}/jobs/#{job}/steps/#{index}/if", step.fetch('if')) if step.key?('if')
                end
            end
        end
        rows
    end

    def self.c_omissions(api)
        omissions = []
        walk(api, 'api') do |value, path|
            next unless value.is_a?(Hash) && value.key?('languages')
            languages = value.fetch('languages')
            if !languages.include?('c') && (%w[ruby python typescript swift] - languages).empty?
                omissions << path
            end
        end
        omissions.sort
    end

    def self.problems(root)
        allowlist = read_json(root, 'conformance/subsets-allowlist.json')
        raise 'unsupported subsets allowlist schema' unless allowlist.fetch('schema_version') == 1
        entries = allowlist.fetch('entries')
        allowed = {}
        entries.each do |entry|
            category = entry.fetch('category')
            raise "invalid subset category #{category.inspect}" unless CATEGORIES.include?(category)
            raise 'classification needs a reason' if entry.fetch('reason').strip.empty?
            entry.fetch('surfaces').each do |surface|
                raise "duplicate allowlist identity #{surface}" if allowed.key?(surface)
                allowed[surface] = entry.fetch('value')
            end
        end
        actual = inventory(root)
        errors = []
        actual.each do |surface, value|
            errors << "unclassified subset: #{surface}" unless allowed.key?(surface) && allowed[surface] == value
            if surface.end_with?('/runners') && value.include?('swift')
                missing = %w[kotlin kotlin-android] - value
                errors << "future runner subset: #{surface} missing #{missing.join(', ')}" unless missing.empty?
            end
        end
        (allowed.keys - actual.keys).sort.each { |surface| errors << "stale subset classification: #{surface}" }
        api = read_json(root, 'conformance/api.json')
        exit_shape = api.fetch('pending_port').reject { |key, _| key == 'note' }
        errors << 'pending_port exit containers changed' unless exit_shape == allowlist.fetch('empty_pending_port')
        walk(api.fetch('pending_port'), 'pending_port') do |value, path|
            errors << "nonempty exit list: #{path}" if value.is_a?(Array) && !value.empty?
        end
        pending = assignment(File.read(File.join(root, 'conformance/driver.py')), 'PENDING_FEATURES')
        errors << 'nonempty driver PENDING_FEATURES exit list' unless pending.match?(/\APENDING_FEATURES\s*=\s*\{\s*\}\z/)
        expected = read_json(root, 'conformance/expected-failures.json')
        errors << 'expected-failures entries must remain empty' unless expected.fetch('entries') == []
        walk(api, 'api') do |value, path|
            errors << "obsolete deferred manifest classification: #{path}" if value.is_a?(String) && value.match?(/\bdeferred\b/i)
        end
        omissions = c_omissions(api)
        frozen = allowlist.fetch('frozen_c_omissions')
        if frozen.fetch('status') != 'accepted'
            errors << 'C omission inventory is not frozen: frozen_c_omissions.status must be "accepted"'
        elsif frozen.fetch('identities').length != 54 || frozen.fetch('identities').uniq.length != 54
            errors << 'C omission inventory must freeze exactly54 unique accepted identities'
        else
            digest = Digest::SHA256.hexdigest(frozen.fetch('identities').sort.join("\n") + "\n")
            if digest != FROZEN_C_OMISSIONS_SHA256 || frozen.fetch('identities_sha256') != FROZEN_C_OMISSIONS_SHA256
                errors << 'C omission frozen identities changed'
            end
            additions = omissions - frozen.fetch('identities')
            additions.each { |identity| errors << "C omission outside frozen inventory: #{identity}" }
        end
        errors
    end
end

if $PROGRAM_NAME == __FILE__
    options = { root: File.expand_path('../..', __dir__) }
    begin
        OptionParser.new do |parser|
            parser.banner = 'Usage: ruby conformance/tools/check_language_subsets.rb [--root SOURCE_ROOT]'
            parser.on('--root PATH', 'Check actual sources copied beneath PATH') { |path| options[:root] = File.expand_path(path) }
        end.parse!
        raise 'unexpected arguments' unless ARGV.empty?
        problems = LanguageSubsets.problems(options.fetch(:root))
        if problems.empty?
            puts 'PASS: actual language subsets classified; frozen C inventory and empty exits preserved'
            exit 0
        end
        warn problems.join("\n")
        warn "FAIL: language subsets (#{problems.length} problems)"
        exit 1
    rescue StandardError => error
        warn "FAIL: language subset input: #{error.message}"
        exit 1
    end
end
