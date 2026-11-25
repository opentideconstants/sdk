#!/usr/bin/env ruby
require 'json'
require_relative 'check_coverage'

abort 'usage: merge_kotlin_shards.rb SHARD0 SHARD1 OUTPUT' unless ARGV.length == 3
root = File.expand_path('../..', __dir__)
shards = ARGV.first(2).map { |path| JSON.parse(File.read(path)) }
report = Coverage.merge_kotlin_shards(root: root, shards: shards, python: ENV.fetch('PYTHON', 'python3'))
File.write(ARGV.fetch(2), JSON.pretty_generate(report) + "\n")
puts "merged #{report.fetch('cases').length} verified cases"
