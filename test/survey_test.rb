#!/usr/bin/env ruby
# frozen_string_literal: true

# The report and its TSV must rank only unresolved method calls.
$LOAD_PATH.unshift File.expand_path("../lib", __dir__)
require "tmpdir"
require "bundler/spinel"

Dir.mktmpdir("survey") do |dir|
  engine = Struct.new(:rev).new("test")
  ledger = Bundler::Spinel::Ledger.new(path: File.join(dir, "ledger.jsonl"))
  survey = Bundler::Spinel::Survey.new(engine: engine, ledger: ledger)
  entries = {
    "one" => %w[unresolved:zip unresolved:each_slice unresolved:send unresolved:require],
    "two" => %w[unresolved:zip load-path:require no-entrypoint static-scan-truncated],
    "three" => ["analyze-oom: timed out", "hard:TracePoint", "rubric:miscompile", "future-status"]
  }
  entries.each do |name, reasons|
    ledger.record(ledger.build(gem: name, version: "1", rev: engine.rev, verdict: "rejected", reasons: reasons))
  end

  tsv = survey.candidates_tsv(entries.keys)
  abort "unexpected candidates: #{tsv}" unless tsv == "count\tcall\n2\tzip\n1\teach_slice\n"
  report = survey.report(entries.keys)
  ["**2** distinct candidate calls (3 occurrences)", "| 2 | no load path",
   "| 1 | analyzer failed", "| 1 | `no-entrypoint` | discovery |",
   "| 1 | `future-status` | other |"].each do |text|
    abort "missing #{text}" unless report.include?(text)
  end
  abort "status-only TSV" unless survey.candidates_tsv(["three"]) == "count\tcall\n"
end
puts "all checks passed"
