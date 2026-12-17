# frozen_string_literal: true

# Tests which refs release_ref.rb lets publish a real release.
# Run: ruby .github/scripts/test/test_release_ref.rb
require 'minitest/autorun'
require_relative '../release_ref'

class ReleaseRefTest < Minitest::Test
    SHA = 'c' * 40

    def check(ref, status: 'ahead')
        compared = []
        reason = ReleaseRef.check(version: '0.1.3', ref: ref, sha: SHA, default_branch: 'main',
            compare: ->(base, head) { compared << [base, head]; status })
        [reason, compared]
    end

    def test_main_may_publish_without_a_compare
        assert_equal [nil, []], check('refs/heads/main')
    end

    def test_release_branch_on_main_may_publish
        reason, compared = check('refs/heads/release/0.1.3', status: 'ahead')
        assert_nil reason
        assert_equal [[SHA, 'main']], compared
        assert_nil check('refs/heads/release/0.1.3', status: 'identical').first
    end

    def test_release_branch_not_on_main_may_not_publish
        assert_match(/not on main \(compare status diverged\)/, check('refs/heads/release/0.1.3', status: 'diverged').first)
        assert_match(/not on main/, check('refs/heads/release/0.1.3', status: 'behind').first)
    end

    def test_release_branch_of_another_version_may_not_publish
        assert_match(/only from main or release\/0\.1\.3/, check('refs/heads/release/0.1.4').first)
    end

    def test_other_branches_and_dry_run_branches_may_not_publish
        assert_match(/only from main/, check('refs/heads/release/dry-run-1').first)
        assert_match(/only from main/, check('refs/heads/feature').first)
        assert_match(/only from main/, check('refs/tags/v0.1.3').first)
    end
end
