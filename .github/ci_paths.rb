# frozen_string_literal: true

require 'json'
require 'open3'

def selected_paths(files)
    shared = files.any? do |path|
        path == '.gitattributes' || path == '.github/ci_paths.rb' ||
            (path.start_with?('conformance/') && !path.match?(%r{\Aconformance/runners/(python|ruby|node|otc-swift|c)/}))
    end
    prefixes = {'python' => %w[python/ conformance/runners/python/],
        'ruby' => %w[ruby/ conformance/runners/ruby/],
        'typescript' => %w[js/ conformance/runners/node/],
        'swift' => %w[swift/ conformance/runners/otc-swift/]}
    selected = prefixes.to_h do |name, paths|
        [name, shared || files.any? { |path| paths.any? { |prefix| path.start_with?(prefix) } || path == ".github/workflows/#{name}.yml" }]
    end
    # The cross workflow owns Swift native qualification as well as interop.
    selected['swift'] ||= files.include?('.github/workflows/cross.yml')
    selected['cross'] = selected.values.any? || files.include?('.github/workflows/cross.yml')
    selected
end

if $PROGRAM_NAME == __FILE__
    event = JSON.parse(File.read(ENV.fetch('GITHUB_EVENT_PATH')))
    event_name = ENV.fetch('GITHUB_EVENT_NAME')
    ref = ENV.fetch('GITHUB_REF', event.fetch('ref', ''))
    strict_swift = event_name == 'pull_request' || (event_name == 'push' && ref != 'refs/heads/main')
    range = case event_name
    when 'pull_request'
        pr = event.fetch('pull_request')
        "#{pr.fetch('base').fetch('sha')}...#{pr.fetch('head').fetch('sha')}"
    when 'push'
        before = event.fetch('before')
        default_branch = event.fetch('repository').fetch('default_branch')
        if event.fetch('ref') == "refs/heads/#{default_branch}"
            "#{before}..#{event.fetch('after')}" unless before == '0' * 40
        else
            # A push can replace the PR run: cover the whole branch, not just its last commit.
            "origin/#{default_branch}...#{event.fetch('after')}"
        end
    end
    files = nil
    if range
        output, error, status = Open3.capture3('git', 'diff', '--name-only', '--no-renames', '-z', range, '--')
        if status.success?
            files = output.split("\0")
        else
            abort "Changed-path comparison unavailable; strict Swift qualification cannot be decided: #{error.strip}" if strict_swift
            warn "Changed-path comparison unavailable; run all active SDK checks: #{error.strip}"
        end
    end
    abort 'Changed-path comparison unavailable; strict Swift qualification cannot be decided' if strict_swift && files.nil?
    # Main/manual/nightly runs without a range retain all active SDK checks.
    selected = files ? selected_paths(files) : %w[python ruby typescript swift cross].to_h { |name| [name, true] }
    # Cost policy is separate from the legacy dependency selections above.
    selected['full_platforms'] = event_name == 'workflow_dispatch' || event_name == 'schedule' || ref == 'refs/heads/main'
    selected['swift_native'] = if strict_swift
        files.any? { |path| path.start_with?('swift/', 'conformance/runners/otc-swift/') }
    else
        selected.fetch('swift')
    end
    result = selected.map { |name, value| "#{name}=#{value}\n" }.join
    File.open(ENV.fetch('GITHUB_OUTPUT'), 'a') { |file| file.write(result) }
    print result
end
