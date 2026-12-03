# frozen_string_literal: true

# Cancels the given workflow runs of this repository that have not completed yet.
# prepare-release.yml uses it to stop its own producer runs when the release cannot go on.
# Usage: ruby .github/scripts/cancel_runs.rb RUN_ID...
require 'json'
require 'open3'

repo = ENV.fetch('GITHUB_REPOSITORY')
ids = ARGV.map { |arg| Integer(arg, 10) }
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
