# frozen_string_literal: true

# Tests which pull request runs release_auto.rb approves.
# Run: ruby .github/scripts/test/test_release_auto.rb
require 'minitest/autorun'
require_relative '../release_auto'

class ReleaseAutoApproveTest < Minitest::Test
    SHA = 'a' * 40
    BRANCH = 'release/0.1.3'

    def setup
        @saved = ENV['GITHUB_REPOSITORY']
        ENV['GITHUB_REPOSITORY'] = 'opentideconstants/sdk'
    end

    def teardown
        ENV['GITHUB_REPOSITORY'] = @saved
    end

    def run_from(repository, branch, sha: SHA, conclusion: 'action_required')
        {'id' => 1, 'conclusion' => conclusion, 'head_sha' => sha, 'head_branch' => branch,
         'head_repository' => {'full_name' => repository}}
    end

    def test_approves_the_release_branch_of_this_repository
        assert ReleaseAuto.approvable?(run_from('opentideconstants/sdk', BRANCH), BRANCH, SHA)
    end

    def test_refuses_a_fork_with_the_same_branch_and_commit
        refute ReleaseAuto.approvable?(run_from('someone/sdk', BRANCH), BRANCH, SHA)
    end

    def test_refuses_another_branch_of_this_repository
        refute ReleaseAuto.approvable?(run_from('opentideconstants/sdk', 'feature'), BRANCH, SHA)
    end

    def test_refuses_another_commit
        refute ReleaseAuto.approvable?(run_from('opentideconstants/sdk', BRANCH, sha: 'b' * 40), BRANCH, SHA)
    end

    def test_refuses_a_run_that_is_not_waiting_for_approval
        refute ReleaseAuto.approvable?(run_from('opentideconstants/sdk', BRANCH, conclusion: 'success'), BRANCH, SHA)
    end
end
