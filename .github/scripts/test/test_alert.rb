# frozen_string_literal: true

# Tests the release failure alert text and its delivery refusals.
# Run: ruby .github/scripts/test/test_alert.rb
require 'json'
require 'minitest/autorun'
require_relative '../alert'

class ReleaseAlertTest < Minitest::Test
    ENVIRONMENT = {
        'NEEDS' => JSON.generate('build' => {'result' => 'success'}, 'publish-npm' => {'result' => 'failure'},
                                 'tag-and-release' => {'result' => 'skipped'}, 'publish-maven' => {'result' => 'cancelled'}),
        'GITHUB_WORKFLOW' => 'Release', 'GITHUB_REF_NAME' => 'main', 'GITHUB_SHA' => '0123456789abcdef0123',
        'GITHUB_SERVER_URL' => 'https://github.com', 'GITHUB_REPOSITORY' => 'opentideconstants/sdk',
        'GITHUB_RUN_ID' => '42', 'RELEASE_VERSION' => '0.1.3'
    }.freeze

    def test_text_uses_the_release_ops_layout_in_pacific_time
        now = Time.utc(2026, 12, 16, 21, 5)
        assert_equal [
            'SDK release failed: Release 0.1.3',
            'Failed jobs: publish-npm (failure), publish-maven (cancelled). Ref main at 0123456789ab. Nothing more is published until this is fixed.',
            'https://github.com/opentideconstants/sdk/actions/runs/42',
            'Open since Dec 16, 1:05 PM PST · 1 occurrence(s)'
        ].join("\n"), ReleaseAlert.text(ENVIRONMENT, now: now)
    end

    def test_summer_time_is_pdt
        assert_equal 'Jul 4, 5:00 AM PDT', ReleaseAlert.pacific(Time.utc(2026, 7, 4, 12))
    end

    def test_missing_webhook_is_a_failure
        assert_match(/no Slack webhook/, ReleaseAlert.deliver('', 'x'))
        assert_match(/no Slack webhook/, ReleaseAlert.deliver(nil, 'x'))
    end

    def test_plain_http_webhook_is_refused
        assert_match(/must be https/, ReleaseAlert.deliver('http://hooks.slack.invalid/x', 'x'))
    end
end
