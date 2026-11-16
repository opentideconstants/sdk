# frozen_string_literal: true

require 'json'
require 'open3'
require 'rbconfig'
require 'tmpdir'

root = File.expand_path('../..', __dir__)
base, base_error, base_status = Open3.capture3('git', 'rev-parse', 'origin/main', chdir: root)
abort base_error unless base_status.success?
base = base.strip
branch = 'refs/heads/fix/ci-manual-full-platforms'
empty = %w[python ruby typescript swift cross].to_h { |name| [name, 'false'] }
active = empty.transform_values { 'true' }
scenarios = [
    ['manual branch', 'workflow_dispatch', branch, {}, active.merge('full_platforms' => 'true', 'swift_native' => 'true')],
    ['manual main', 'workflow_dispatch', 'refs/heads/main', {}, active.merge('full_platforms' => 'true', 'swift_native' => 'true')],
    ['scheduled branch', 'schedule', branch, {}, active.merge('full_platforms' => 'true', 'swift_native' => 'true')],
    ['pull request', 'pull_request', 'refs/pull/1/merge', {'pull_request' => {'base' => {'sha' => base}, 'head' => {'sha' => base}}}, empty.merge('full_platforms' => 'false', 'swift_native' => 'false')],
    ['branch push', 'push', branch, {'before' => base, 'after' => base, 'ref' => branch, 'repository' => {'default_branch' => 'main'}}, empty.merge('full_platforms' => 'false', 'swift_native' => 'false')],
    ['main push', 'push', 'refs/heads/main', {'before' => base, 'after' => base, 'ref' => 'refs/heads/main', 'repository' => {'default_branch' => 'main'}}, empty.merge('full_platforms' => 'true', 'swift_native' => 'false')]
]
failures = []
scenarios.each do |name, event_name, ref, event, expected|
    Dir.mktmpdir('otc-ci-paths-') do |directory|
        event_path = File.join(directory, 'event.json')
        output_path = File.join(directory, 'output')
        File.write(event_path, JSON.generate(event))
        environment = {'GITHUB_EVENT_NAME' => event_name, 'GITHUB_REF' => ref,
            'GITHUB_EVENT_PATH' => event_path, 'GITHUB_OUTPUT' => output_path}
        stdout, stderr, status = Open3.capture3(environment, RbConfig.ruby, '.github/ci_paths.rb', chdir: root)
        expected_output = expected.map { |key, value| "#{key}=#{value}\n" }.join
        output = File.file?(output_path) ? File.read(output_path) : nil
        puts "#{name}: exit=#{status.exitstatus}\n#{stdout}"
        if !status.success? || !stderr.empty? || stdout != expected_output || output != expected_output
            failures << "FAIL: #{name}: expected #{expected_output.inspect}; stdout=#{stdout.inspect}; output=#{output.inspect}; stderr=#{stderr.inspect}; exit=#{status.exitstatus}"
        else
            puts "PASS: #{name}"
        end
    end
end
warn failures.join("\n") unless failures.empty?
puts "ci_paths controls: #{failures.empty? ? 'PASS' : 'FAIL'}"
exit(failures.empty? ? 0 : 1)
