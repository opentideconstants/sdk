# frozen_string_literal: true

# Sends one Slack message about a failed release run, in the release-ops alert format:
# title, body, run URL, then "Open since <Pacific time> · N occurrence(s)".
# The workflows run it only for a real release on main or release/VERSION, never for a
# branch or a dry run. With no webhook, or when Slack refuses the message, it fails, so the
# run's own failure notice still reaches the owner.
# Usage: ruby .github/scripts/alert.rb
#   Reads OTC_ALERT_SLACK_WEBHOOK_URL, NEEDS (toJSON(needs)), GITHUB_WORKFLOW, GITHUB_REF_NAME,
#   GITHUB_SHA, GITHUB_SERVER_URL, GITHUB_REPOSITORY, GITHUB_RUN_ID and RELEASE_VERSION (optional).
require 'json'
require 'net/http'
require 'time'
require 'uri'

module ReleaseAlert
    module_function

    def pacific(time)
        previous = ENV['TZ']
        ENV['TZ'] = 'America/Los_Angeles'
        Time.at(time.to_r).localtime.strftime('%b %-d, %-I:%M %p %Z')
    ensure
        ENV['TZ'] = previous
    end

    def text(env, now: Time.now)
        needs = JSON.parse(env.fetch('NEEDS', '{}'))
        failed = needs.select { |_, job| %w[failure cancelled].include?(job['result']) }.map { |name, job| "#{name} (#{job['result']})" }
        version = env['RELEASE_VERSION'].to_s
        title = "SDK release failed: #{env.fetch('GITHUB_WORKFLOW')}#{version.empty? ? '' : " #{version}"}"
        body = "Failed jobs: #{failed.empty? ? 'see the run' : failed.join(', ')}. " \
               "Ref #{env.fetch('GITHUB_REF_NAME')} at #{env.fetch('GITHUB_SHA')[0, 12]}. Nothing more is published until this is fixed."
        url = "#{env.fetch('GITHUB_SERVER_URL')}/#{env.fetch('GITHUB_REPOSITORY')}/actions/runs/#{env.fetch('GITHUB_RUN_ID')}"
        [title, body, url, "Open since #{pacific(now)} · 1 occurrence(s)"].join("\n")
    end

    # Returns nil when Slack accepted the message, or the reason it did not.
    def deliver(url, message)
        return 'no Slack webhook is configured (OTC_ALERT_SLACK_WEBHOOK_URL)' if url.to_s.empty?
        uri = URI(url)
        return 'the webhook must be https' unless uri.scheme == 'https'
        response = Net::HTTP.start(uri.host, uri.port, use_ssl: true, open_timeout: 10, read_timeout: 20) do |http|
            http.post(uri.request_uri, JSON.generate('text' => message), 'content-type' => 'application/json')
        end
        response.code == '200' && response.body.to_s.strip == 'ok' ? nil : "Slack returned HTTP #{response.code}"
    rescue StandardError => error
        "Slack delivery failed: #{error.class}"
    end
end

if $PROGRAM_NAME == __FILE__
    message = ReleaseAlert.text(ENV)
    puts message
    reason = ReleaseAlert.deliver(ENV['OTC_ALERT_SLACK_WEBHOOK_URL'], message)
    abort "::error::alert not delivered: #{reason}" if reason
    puts 'alert delivered'
end
