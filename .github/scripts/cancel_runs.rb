# frozen_string_literal: true

# Cancels the given producer runs of this repository that have not completed yet.
# prepare-release.yml uses it to stop its own producer runs when the release cannot go on.
# A run is cancelled only if it is a workflow_dispatch run of a required producer workflow
# on the expected commit. Fails when given no run IDs, or when any run cannot be checked or
# cancelled.
# Usage: ruby .github/scripts/cancel_runs.rb --sha COMMIT RUN_ID...
require 'json'
require 'open3'
require_relative '../../conformance/tools/check_coverage'

args = ARGV.dup
abort 'usage: cancel_runs.rb --sha COMMIT RUN_ID...' unless args.shift == '--sha'
sha = args.shift.to_s
abort "invalid commit '#{sha}'" unless sha.match?(/\A[0-9a-f]{40}\z/)
abort 'no run IDs given; nothing would be cancelled' if args.empty?
ids = args.map do |arg|
    abort "invalid run ID '#{arg}'" unless arg.match?(/\A[1-9][0-9]*\z/)
    Integer(arg, 10)
end

# The same producer set the release gate requires (see release.yml).
rows = RequirementSelection.select(JSON.parse(File.read(File.expand_path('../../conformance/runs.json', __dir__))).fetch('runs'),
    requirement: 'full', event: 'workflow_dispatch')
producers = rows.map do |row|
    workflow = row.fetch('job').split('/').first
    ".github/workflows/#{workflow == 'kotlin.yml' ? 'parity.yml' : workflow}"
end.uniq
abort 'empty required producer set' if producers.empty?

repo = ENV.fetch('GITHUB_REPOSITORY')
failed = false
ids.each do |id|
    output, error, status = Open3.capture3('gh', 'api', "repos/#{repo}/actions/runs/#{id}")
    unless status.success?
        warn "::warning::cannot read run #{id}: #{error.strip}"
        failed = true
        next
    end
    run = JSON.parse(output)
    name = File.basename(run.fetch('path'))
    unless producers.include?(run.fetch('path')) && run.fetch('event') == 'workflow_dispatch' && run.fetch('head_sha') == sha
        warn "::warning::not cancelling run #{id}: #{run.fetch('path')} #{run.fetch('event')} on #{run.fetch('head_sha')} " \
            "is not a required producer dispatched on #{sha}"
        failed = true
        next
    end
    if run.fetch('status') == 'completed'
        puts "#{name}: run #{id} already #{run.fetch('conclusion')}"
        next
    end
    _, error, status = Open3.capture3('gh', 'api', '--method', 'POST', "repos/#{repo}/actions/runs/#{id}/cancel")
    if status.success?
        puts "#{name}: cancelled run #{id}"
    else
        warn "::warning::cannot cancel #{name} run #{id}: #{error.strip}"
        failed = true
    end
end
exit(failed ? 1 : 0)
