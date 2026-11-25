#!/usr/bin/env ruby
require 'json'
require_relative 'check_coverage'

abort 'usage: merge_kotlin_shards.rb SHARD0 SHARD1 [SHARD2] OUTPUT' unless [3, 4].include?(ARGV.length)
root = File.expand_path('../..', __dir__)
output = ARGV.last
shards = ARGV[0...-1].map { |path| JSON.parse(File.read(path)) }
report = Coverage.merge_kotlin_shards(root: root, shards: shards, python: ENV.fetch('PYTHON', 'python3'))
File.write(output, JSON.pretty_generate(report) + "\n")
puts "merged #{report.fetch('cases').length} verified cases"
