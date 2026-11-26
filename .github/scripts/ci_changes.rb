#!/usr/bin/env ruby
require 'json'
require 'open3'

target = ARGV.fetch(0)
targets = {'python' => 'python', 'ruby' => 'ruby', 'typescript' => 'js', 'c' => 'c', 'kotlin' => 'kotlin', 'cross' => nil}
abort 'unknown CI target' unless targets.key?(target)
event = ENV.fetch('GITHUB_EVENT_NAME')
relevant = true
if event == 'pull_request'
    payload = JSON.parse(File.read(ENV.fetch('GITHUB_EVENT_PATH')))
    pull = payload.fetch('pull_request')
    base = pull.fetch('base').fetch('sha')
    head = pull.fetch('head').fetch('sha')
    abort 'invalid pull request revision' unless [base, head].all? { |sha| sha.match?(/\A[0-9a-f]{40}\z/) }
    output, error, status = Open3.capture3('git', 'diff', '--name-only', '--no-ext-diff', '--no-renames', '-z', "#{base}...#{head}")
    abort "cannot determine changed paths: #{error.strip}" unless status.success?
    roots = %w[python ruby js c kotlin swift]
    relevant = output.split("\0").any? do |path|
        next false if path.start_with?('docs/') || path.match?(/\.(?:md|mdx)\z/i)
        if path.start_with?('.github/workflows/')
            path == ".github/workflows/#{target}.yml"
        else
            root = path.split('/', 2).first
            !roots.include?(root) || target == 'cross' || roots.include?(root) && root == targets[target]
        end
    end
end
File.open(ENV.fetch('GITHUB_OUTPUT'), 'a') { |output| output.puts("relevant=#{relevant}") }
puts "#{target} CI relevant: #{relevant}"
