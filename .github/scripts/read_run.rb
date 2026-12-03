# frozen_string_literal: true

# Reads one Actions run of a repository with `gh api`.
# A run that a workflow dispatch has just created can return HTTP 404 for a few seconds
# (prepare-release run 47198696755 failed this way), so a 404 is retried before it is
# reported. Any other error is reported at once.
# Returns [run, nil] on success, or [nil, error] on failure.
require 'json'
require 'open3'

module ReadRun
    ATTEMPTS = 6
    DELAY = 5

    def self.call(repo, id, attempts: ATTEMPTS, delay: DELAY)
        error = nil
        attempts.times do |attempt|
            sleep delay if attempt.positive?
            output, error, status = Open3.capture3('gh', 'api', "repos/#{repo}/actions/runs/#{id}")
            return [JSON.parse(output), nil] if status.success?
            error = error.strip
            break unless error.include?('(HTTP 404)')
        end
        [nil, error]
    end
end
