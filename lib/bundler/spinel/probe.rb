require "open3"
require "tmpdir"
require "timeout"
require "ripper"

module Bundler
  module Spinel
    # Decides a compatibility verdict for an unpacked gem against the current
    # Spinel engine. Two complementary signals, because Spinel's failure modes
    # are *not* exit codes:
    #
    #   1. COMPILE SIGNAL. Spinel never exits non-zero on unsupported Ruby; it
    #      emits `warning: ... cannot resolve call to 'X' ... (emitting 0)` and
    #      degrades the call to a no-op. So we compile the gem's lib entrypoints
    #      with `spinel -c` and parse stderr. An unresolved-call warning names
    #      the exact missing feature (`unresolved:eval`), which is what makes the
    #      verdict forward-compatible — re-probing under a newer engine clears it
    #      the moment Spinel learns that call.
    #
    #   2. STATIC RISK SIGNAL. Some constructs (define_method, instance_eval, a
    #      bare `send`) are degraded with *no* warning at all, and dead-code
    #      elimination can hide an unsupported call that's defined-but-uncalled
    #      in a library. So we also scan the source for known-risky tokens. These
    #      don't reject on their own (the gem may never hit that path) but they
    #      downgrade `clean` → `risky`.
    #
    # NEITHER signal catches Spinel's *silent miscompiles* (local-var-name
    # collapse, Int-0-as-nil). Only the `verified` rung — running the gem's own
    # tests through a Spinel-compiled harness — does. The lock-time gate trusts
    # `clean`; only a curated whitelist / platform variant trusts `verified`.
    class Probe
      # An unsupported *call* — the strongest, most precise signal, and the one
      # that's forward-compatible (names the exact feature Spinel lacks today).
      UNRESOLVED_CALL = /cannot resolve call to '([^']+)'/.freeze
      # A `require "x"` Spinel couldn't follow. The probe gives the compiler the
      # gem's own lib/ as a search root (`-I`, see run_spinel), so the gem's
      # split files resolve; what surfaces here is another gem or a stdlib
      # Spinel doesn't ship. Informational, NOT a standalone reject. Two
      # spellings: the older `require "x" could not be resolved`, and since
      # 2026.11.29 `cannot load such file -- x (the require raises LoadError
      # when it runs)`.
      UNRESOLVED_REQUIRE = /require "([^"]+)" could not be resolved|cannot load such file -- ([^\s(]+)/.freeze
      # Since the #1383 fix, an unresolvable plain `require` no longer warns +
      # continues (exit 0) — it's emitted as an unsupported CallNode and the
      # compile EXITS NON-ZERO. On the whole 189k corpus that turned ~thousands
      # of previously-`clean` gems (the universal `require "gem/version"` idiom)
      # into spurious `analyze-failed`. We detect this exact form so a
      # require-ONLY compile failure is classified as the no-load-path
      # limitation, not a codegen failure. (b60fbd7; see harness/findings.)
      REQUIRE_CALL_FAIL = /unsupported call:.*CallNode `require`/.freeze
      # A genuine codegen/compile failure — the C compiler choked, the analyzer
      # died, or an unsupported construct OTHER than a plain require. Presence of
      # any of these means the failure is real, not just the load-path limit.
      HARD_COMPILE_ERROR = %r{
        out\.c:\d+.*\berror:        |   # gcc error on emitted C
        \bfatal\b                   |
        \bSegmentation\ fault\b     |
        \banalyze\ failed\b         |
        unsupported\ puts\ argument |   # an unsupported non-require construct
        unsupported\ call:\ (?!.*CallNode\ `require`)  # any non-require unsupported call
      }ix.freeze
      ANALYZE_FAILED = /\b(analyze failed|fatal)\b/i.freeze

      # Spinel's analyze pass can spin for minutes on pathological inputs (no
      # internal bound). In a wholesale survey that's indistinguishable from a
      # hang, so we cap each compile and treat an overrun as its own reject
      # reason — `analyze-timeout` is itself a useful roadmap signal (which gems
      # blow up the analyzer). Override with SPINEL_COMPILE_TIMEOUT (seconds).
      COMPILE_TIMEOUT = Integer(ENV.fetch("SPINEL_COMPILE_TIMEOUT", "60"))

      # The compiler's own refusal lines: `spinel: <file>:<line>: unsupported …`.
      # The first one is recorded verbatim as the verdict's `detail`, because
      # the reason vocabulary collapses every such refusal to `analyze-failed`
      # — reading the 833 generic refusals at 2026.10.25 meant re-compiling
      # each gem just to see the message. Warnings are not refusals, and the
      # `N refusal(s), nothing written` trailer is a count, not a cause.
      SPINEL_LINE = /\Aspinel: /.freeze
      SPINEL_NOISE = /\Aspinel: (?:\S+:\d+: warning:|\d+ refusals?, nothing written)/.freeze
      DETAIL_MAX = 300

      # Tokens whose mere presence in `lib/**/*.rb` makes the gem a definite
      # Spinel reject — there's no path under which the compile would succeed,
      # so we skip the (expensive) spinel call entirely and record a `rejected`
      # verdict from the static scan alone. Constructs that put a gem outside
      # the AOT closed-world model entirely. Metaprogramming tokens like
      # `define_method` stay in RISK_TOKENS below — they degrade silently, so
      # the compile signal is still the right call there.
      # Thread/Mutex lived here until matz/spinel#1360 made them *run*, then in
      # RISK_TOKENS until release 2026.09.12 made threads a true M:N runtime —
      # they now carry no static flag at all (see RISK_TOKENS below).
      # TracePoint/set_trace_func stay — there is no degenerate-but-correct
      # lowering for runtime tracing.
      HARD_REJECT_TOKENS = {
        /\bTracePoint\b/     => "TracePoint",
        /\bset_trace_func\b/ => "set_trace_func"
      }.freeze

      # token => reason. Tokens Spinel cannot honour and may silently no-op.
      #
      # Thread/Mutex/Mutex_m USED to live here. They were hard-rejects until
      # matz/spinel#1360 made them *run* (single-threaded, carrying the block's
      # value), which demoted them to a risk: correct for defensive use, but
      # degenerate for genuine concurrency. Release 2026.09.12 finished that
      # migration — `Thread` is a true M:N runtime with no GVL (N OS workers,
      # real Mutex/Queue/SizedQueue/ConditionVariable, a ~10ms preemption
      # quantum), so the "degenerate" half of the premise is gone and the flag
      # with it. Verified at 112bae85 against CRuby 3.4.9: 8 threads summing
      # through a Mutex plus a Queue producer/consumer are byte-identical, and
      # 4 threads each sleeping 1s join in under 2s (a single-threaded lowering
      # takes 4s). The residual caveats need no static token — Monitor#class
      # reports a name, the FIFO hang is macOS-only (the catalog builds on
      # Linux), and Fiber/Thread #inspect refuses to COMPILE, which the compile
      # probe already catches. See harness/findings/
      # thread-classifier-stale-112bae85.md.
      RISK_TOKENS = {
        /\beval\s*\(/                  => "eval",
        /\binstance_eval\b/            => "instance_eval",
        /\b(class|module)_eval\b/      => "class_eval",
        /\bdefine_method\b/            => "define_method",
        /\bmethod_missing\b/           => "method_missing",
        /\brespond_to_missing\?/       => "respond_to_missing",
        /\bconst_missing\b/            => "const_missing",
        /\.send\s*\(/                  => "send",
        /\bpublic_send\b/              => "public_send",
        /\bObjectSpace\b/              => "objectspace",
        /\b(TracePoint|set_trace_func)\b/ => "tracepoint",
        /\bbinding\b/                  => "binding"
      }.freeze

      def initialize(engine, ledger)
        @engine = engine
        @ledger = ledger
      end

      # gem_name, version, dir(unpacked) -> recorded Ledger::Verdict
      def probe(gem_name, version, dir)
        @engine.ensure!

        # Fail fast on cheap static signals before spending the spinel-compile
        # budget — no entrypoint, a C extension, or a top-level token Spinel
        # will never support → record `rejected` and skip the compile.
        if (fast = static_hard_reject(dir, gem_name))
          return @ledger.record(@ledger.build(
            gem: gem_name, version: version, rev: @engine.rev,
            verdict: "rejected", reasons: fast, risks: [], probe: "static"
          ))
        end

        sig = compile_signal(dir, gem_name)
        risks = static_signal(dir, gem_name)
        # Unfollowed requires are notes, not rejections — record them so a human
        # can see when a verdict is entangled with the no-load-path limitation.
        risks += sig[:requires].map { |r| "needs:#{r}" }

        verdict, reasons =
          if !sig[:calls].empty?
            # Genuine unsupported call(s): unambiguous, forward-compatible reject.
            ["rejected", sig[:calls].map { |s| "unresolved:#{s}" }]
          elsif sig[:timed_out]
            # Analyzer ran past the cap — pathological for Spinel, not the gem.
            ["rejected", ["analyze-timeout"]]
          elsif sig[:require_only_fail]
            # Compile failed solely on an unresolvable plain `require` (b60fbd7
            # hard-fails these where cb23cc6 warned + continued). That's the
            # no-load-path limitation, not a codegen failure — a real Spinel
            # project vendors deps so the require resolves. Classify as the
            # load-path limit (risky), keeping the needs: notes below.
            ["risky", ["load-path:require"]]
          elsif sig[:analyze_failed] || !sig[:exit_ok]
            ["rejected", ["analyze-failed"]]
          elsif !static_only_risks(risks).empty?
            ["risky", []]
          else
            ["clean", []]
          end

        @ledger.record(@ledger.build(
          gem: gem_name, version: version, rev: @engine.rev,
          verdict: verdict, reasons: reasons.uniq, risks: risks.uniq, probe: "compile+scan",
          detail: sig[:detail]
        ))
      end

      private

      # Compile the gem's lib entrypoints as a Spinel program; classify stderr.
      def compile_signal(dir, gem_name)
        entries = entrypoints(dir, gem_name)
        return { calls: [], requires: [], analyze_failed: true, exit_ok: false, timed_out: false, detail: nil } if entries.empty?

        calls = []
        requires = []
        analyze_failed = false
        exit_ok = true
        timed_out = false
        require_fail = false   # saw the new unresolvable-require hard-fail form
        hard_error = false     # saw a genuine codegen/analyzer failure
        detail = nil           # the first `spinel:` refusal line, verbatim
        Dir.mktmpdir do |tmp|
          entries.each do |f|
            out, ok, hit_timeout = run_spinel(f, File.join(tmp, "out.c"), search_root(dir))
            exit_ok &&= ok
            timed_out ||= hit_timeout
            analyze_failed ||= out =~ ANALYZE_FAILED ? true : false
            require_fail ||= out =~ REQUIRE_CALL_FAIL ? true : false
            hard_error ||= out =~ HARD_COMPILE_ERROR ? true : false
            out.scan(UNRESOLVED_CALL) { |m| calls << m[0] }
            out.scan(UNRESOLVED_REQUIRE) { |m| requires << (m[0] || m[1]) }
            detail ||= first_spinel_line(out, dir)
          end
        end
        # A compile that failed ONLY because a plain `require` is unresolvable
        # (no real codegen error, no other unsupported call) is the documented
        # no-load-path limitation, not a failure of the gem's own code.
        require_only_fail = !exit_ok && !timed_out && require_fail && !hard_error && calls.empty?
        { calls: calls.uniq, requires: requires.uniq,
          analyze_failed: analyze_failed, exit_ok: exit_ok, timed_out: timed_out,
          require_only_fail: require_only_fail, detail: detail }
      end

      # First compiler refusal line in `out`, or nil. Paths are shortened so
      # the record doesn't depend on where the gem was unpacked or the engine
      # installed: the gem dir prefix is dropped, and a bundled-stdlib path
      # becomes `packages/…`.
      def first_spinel_line(out, dir)
        line = out.scrub.each_line.find { |l| l =~ SPINEL_LINE && l !~ SPINEL_NOISE }
        return nil unless line

        line.strip
            .sub("#{File.expand_path(dir)}/", "").sub("#{dir}/", "")
            .sub(%r{\S*/packages/}, "packages/")[0, DETAIL_MAX]
      end

      # Run `spinel -c FILE -o OUT_C` with a wall-clock cap. Returns
      # [combined_output, exit_ok, timed_out]. The compiler is a shell script
      # that forks spinel_analyze, so on timeout we KILL the whole process group
      # (pgroup: true makes the child its own group leader) — killing just the
      # spinel pid would orphan the spinning analyzer.
      #
      # `-I ROOT` gives the compiler the gem's own require root, as `ruby -I lib`
      # does. Until 2026.11.29 a plain `require "gem/part"` it could not find
      # was skipped; now the compile refuses it or the program raises LoadError,
      # so probing without the root measures our invocation, not the gem.
      def run_spinel(file, out_c, root = nil)
        args = [@engine.bin, "-c", file, "-o", out_c]
        args += ["-I", root] if root
        Open3.popen2e(*args, pgroup: true) do |stdin, out_io, wait_thr|
          stdin.close
          output = +""
          reader = Thread.new { output << out_io.read }
          begin
            Timeout.timeout(COMPILE_TIMEOUT) { wait_thr.value }
            reader.join
            [output, wait_thr.value.success?, false]
          rescue Timeout::Error
            begin
              Process.kill("-KILL", wait_thr.pid)
            rescue StandardError
              nil
            end
            reader.join
            [output, false, true]
          end
        end
      end

      # Returns an array of reasons when the gem is rejectable from a static
      # look alone (cheap; saves a spinel compile), or nil if normal probing
      # should run. Covers: no entrypoint (lib/<gem>.rb absent and no
      # lib/*.rb), a C extension (ext/*.c — Spinel doesn't compile C exts),
      # and top-level HARD_REJECT_TOKENS in lib/**/*.rb.
      # Wall-clock budget for each whole-lib static scan. Pathological gems
      # exist (too_heavy_gem: 17,577 one-line lib files) where per-file lexing
      # pins the probe for many minutes; past budget we stop scanning and let
      # the compile signal (which only follows the entrypoint's require tree)
      # carry the verdict.
      STATIC_SCAN_BUDGET = 30 # seconds

      def static_hard_reject(dir, gem_name)
        return ["no-entrypoint"] if entrypoints(dir, gem_name).empty?
        return ["c-extension"] if Dir[File.join(dir, "ext", "**", "*.{c,cpp,cc,h}")].any?

        deadline = Time.now + STATIC_SCAN_BUDGET
        source_files(dir, gem_name).each do |f|
          break if Time.now > deadline
          src = code_only(File.read(f).scrub)
          HARD_REJECT_TOKENS.each do |re, reason|
            return ["hard:#{reason}"] if src =~ re
          end
        end
        nil
      end

      # The gem's shipped code files for the static scans. Rubygems shape:
      # lib/**. Spin shape: <name>.rb + <name>/** (test/, oracle/, examples/
      # at the root are harness legs, not shipped code).
      def source_files(dir, gem_name)
        return Dir[File.join(dir, "lib", "**", "*.rb")] unless File.exist?(File.join(dir, "spin.toml"))

        base = [gem_name.to_s.tr("-", "_"), gem_name.to_s].uniq
               .find { |c| File.exist?(File.join(dir, "#{c}.rb")) }
        return [] unless base
        [File.join(dir, "#{base}.rb")] + Dir[File.join(dir, base, "**", "*.rb")]
      end

      # Risks from the static source scan (exclude the `needs:` require notes).
      def static_only_risks(risks)
        risks.reject { |r| r.start_with?("needs:") }
      end

      # The gem's require root, given to the compiler as `-I`: lib/, or the
      # package root for the spin shape. nil when there is none.
      def search_root(dir)
        return dir if File.exist?(File.join(dir, "spin.toml"))

        lib = File.join(dir, "lib")
        File.directory?(lib) ? lib : nil
      end

      # The gem's conventional require targets: lib/<name>.rb, else top-level
      # lib/*.rb, then lib/a/b.rb for a-b when no top-level files exist.
      # Spinel inlines their require_relatives, so compiling the entry
      # pulls in the whole tree. Spin package shape (spin.toml at the root):
      # the require root IS the root — <name>.rb beside <name>/, no lib/.
      def entrypoints(dir, gem_name)
        if File.exist?(File.join(dir, "spin.toml"))
          [gem_name.tr("-", "_"), gem_name].uniq.each do |cand|
            main = File.join(dir, "#{cand}.rb")
            return [main] if File.exist?(main)
          end
          return []
        end

        lib = File.join(dir, "lib")
        return [] unless File.directory?(lib)

        main = File.join(lib, "#{gem_name}.rb")
        return [main] if File.exist?(main)

        files = Dir[File.join(lib, "*.rb")]
        return files unless files.empty? && gem_name.include?("-")

        nested = File.join(lib, "#{gem_name.tr('-', '/')}.rb")
        File.file?(nested) ? [nested] : []
      end

      def static_signal(dir, gem_name = nil)
        risks = []
        # C-extension gems can't be compiled by Spinel at all.
        risks << "c-extension" if Dir[File.join(dir, "ext", "**", "*.{c,cpp,cc,h}")].any?

        deadline = Time.now + STATIC_SCAN_BUDGET
        source_files(dir, gem_name).each do |f|
          if Time.now > deadline
            risks << "static-scan-truncated"
            break
          end
          src = code_only(File.read(f).scrub)
          RISK_TOKENS.each { |re, reason| risks << reason if src =~ re }
        end
        risks.uniq
      end

      # Lexer token types whose text is *not code* — comments and the contents of
      # string / heredoc / regexp / %w literals. Dropping them before the risk
      # scan stops a construct merely *named* in a comment or string from firing
      # a false `risky` (OriPekelman/spinelgems#1).
      NONCODE_TOKENS = %i[on_comment on_embdoc on_embdoc_beg on_embdoc_end
                          on_tstring_content].freeze

      # Source with comments + literal contents stripped, for the risk scan.
      # Ripper.lex is tolerant; if it can't lex (returns nil / raises) we fall
      # back to the raw source rather than under-report.
      #
      # SAFETY: CRuby's Ripper.lex/.sexp *segfault* (not raise) on some malformed
      # input — e.g. a gem that ships an ERB template as a plain `.rb`
      # (astrapi-0.0.7/lib/template_lexer.rb: `module <%=mm.name%>` inside a
      # nested `case`; minimal 39-line repro filed at bugs.ruby-lang.org). A SEGV
      # can't be rescued, so one such gem killed the whole single-threaded
      # `survey` aggregation before report.md was written. Gate on Prism (the
      # safe default parser, which never crashes and correctly reports the input
      # as invalid): if the source doesn't parse, skip Ripper and fall back to
      # the raw source. Remove the gate once the Ripper SEGV is fixed upstream.
      def code_only(src)
        return src unless prism_parseable?(src)

        toks = Ripper.lex(src)
        return src if toks.nil? || toks.empty?

        toks.map { |(_pos, type, tok, _state)| NONCODE_TOKENS.include?(type) ? "" : tok }.join
      rescue StandardError
        src
      end

      # True only if Prism can fully parse `src`. Conservative: any error (or a
      # missing Prism) returns false, so the caller skips Ripper rather than risk
      # the un-rescuable SEGV.
      def prism_parseable?(src)
        require "prism"
        Prism.parse(src).success?
      rescue StandardError, LoadError
        false
      end
    end
  end
end
