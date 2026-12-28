require "open3"
require_relative "localizer"

module Bundler
  module Spinel
    # The `verified` rung: differential testing. Runs a smoke program that
    # exercises the gem once under CRuby and once compiled by Spinel, and
    # compares stdout. This is the *only* signal that catches Spinel's silent
    # miscompiles (local-var-name collapse, Int-0-as-nil) — they emit no warning
    # and exit 0, so the cheap probe can't see them, but a differential run does:
    # CRuby and the miscompiled binary diverge.
    #
    #   match, behaviour smoke -> verified  (CRuby and Spinel agree on real use)
    #   match, require-only     -> loaded    (loads+runs identically; logic untested)
    #   mismatch                -> rejected  (reason: miscompile, with a short diff)
    #   no build                -> rejected  (reason: build-error / run-error)
    #
    # The smoke is the unit of trust. The require-only default smoke only proves
    # the gem loads identically (`loaded`); pass `--smoke FILE` (a snippet that
    # drives the gem's API and prints deterministic output) to actually verify
    # behaviour (`verified`). Verification is only as good as the smoke — which is
    # why it's opt-in and human-supplied. (A `loaded` gem can still silently
    # miscompile in logic the require-only smoke never ran — observed in practice.)
    class Verifier
      HARNESS = "__spinel_verify.rb".freeze

      def initialize(engine, ledger)
        @engine = engine
        @ledger = ledger
      end

      # full: when true, the harness force-requires *every* .rb under the gem's
      # lib/ (not just the entrypoint) before the smoke body. This defeats the
      # `autoload`/lazy-`require` masking that lets a constant-only smoke pass
      # `verified` while the gem's real surface (client/transport/serialization)
      # never compiled — the qdrant-ruby spike (spinelgems#4). The verdict
      # vocabulary is unchanged; the probe is tagged `verify-full` so the
      # whole-surface signal stays distinguishable in the ledger from the
      # entrypoint-only `verify`.
      # rbs: a gem's shipped sig/*.rbs acts as the type root for the Spinel
      # compile (spinelgems#13). `--rbs` re-pins *uncalled* public methods'
      # param/return/ivar types that whole-program inference would otherwise
      # widen to int/poly for lack of a call site — the failure mode hand-written
      # seed blocks exist to patch. :auto (default) uses <dir>/sig when it
      # contains .rbs files; a String is an explicit root; nil/false disables.
      def verify(gem_name, version, dir, smoke: nil, full: false, rbs: :auto)
        @engine.ensure!
        source = harness_source(gem_name, dir, smoke, full)
        unless source
          return @ledger.record(@ledger.build(
            gem: gem_name, version: version, rev: @engine.rev,
            verdict: "rejected", reasons: ["no-entrypoint"], probe: full ? "verify-full" : "verify"
          ))
        end
        rbs_root = resolve_rbs_root(dir, rbs)
        harness = File.join(dir, HARNESS)
        File.write(harness, source)

        ruby_out, ruby_err, ruby_ok = run_ruby(harness, dir)
        spin_out, spin_err, spin_ok = run_spinel(harness, rbs_root, include_root(dir))

        verdict, reasons = classify(ruby_ok, spin_ok, ruby_out, spin_out, spin_err, behavior: !smoke.nil?)
        # Tag *why* (the spinelgems#4 usability rubric) so a failure says what it'd
        # take, not just "rejected". Prepended to reasons as `rubric:<tag>`.
        unless verdict == "verified" || verdict == "loaded" || verdict == "clean"
          reasons = ["rubric:#{rubric(ruby_ok, ruby_err, spin_ok, spin_err, ruby_out, spin_out, gem_name)}"] + reasons
        end
        # Self-localize a miscompile: a `diff:L2 cruby=… spinel=…` reason says
        # the outputs differ but not where the value went wrong. The bisector
        # traces the still-on-disk harness (require_relative'd gem files included)
        # and, when it pins a diverging scalar, appends `localized:<file>:<line>
        # <var> cruby=… spinel=…`. Best-effort: nil when it can't localize.
        if verdict == "rejected" && reasons.include?("miscompile")
          # Note: the bisector compiles without the sig root, so localization of
          # an rbs-seeded build is best-effort (bisect.sh has no --rbs passthrough).
          loc = Localizer.new(@engine).localize(harness)
          reasons += [loc] if loc
        end
        # Provenance: the verdict was reached with the gem's sig/ as type root —
        # legible in the ledger/notes, ignored by the site's sticky logic.
        reasons += ["rbs:sig"] if rbs_root
        @ledger.record(@ledger.build(
          gem: gem_name, version: version, rev: @engine.rev,
          verdict: verdict, reasons: reasons, probe: full ? "verify-full" : "verify"
        ))
      ensure
        File.delete(harness) if harness && File.exist?(harness)
      end

      private

      # The spinelgems#4 usability rubric: classify *why* a gem isn't verified,
      # from the CRuby-vs-Spinel attribution + the spinel warnings/errors. One
      # short tag, stored as `rubric:<tag>` in the verdict reasons.
      #
      #   needs-dep      — fails under CRuby too (not self-contained: needs an
      #                    external gem / TLS that the harness doesn't provide)
      #   load-path      — Spinel ignored a plain `require "gem/part"` (no load
      #                    path); the gem's real classes never compiled
      #   needs-stdlib   — Spinel ignored a `require` of a stdlib it doesn't ship
      #   codegen        — a C compile error on ordinary Ruby — a real Spinel bug
      #   miscompile     — compiles + runs, but output diverges from CRuby
      #   unsupported    — a call Spinel can't resolve (silently emits 0)
      #   build-error    — some other build/run failure
      def rubric(ruby_ok, ruby_err, spin_ok, spin_err, ruby_out, spin_out, gem_name)
        unless ruby_ok
          e = ruby_err.to_s
          return "needs-dep" if e =~ /cannot load such file|LoadError|OpenSSL|openssl/i
          return "smoke-error"
        end
        if spin_ok && ruby_out != spin_out
          return "miscompile"
        end
        # spin build/run failure — read the spinel warnings/errors.
        if (m = spin_err.match(/could not be resolved \(no ([^\s)]+?)\.rb/))
          missing = m[1]
          stem = gem_name.tr("-", "_").split("/").first.to_s
          return "load-path" if missing.include?("/") || missing.start_with?(gem_name.tr("-", "/")) || missing.include?(stem)
          return "needs-stdlib"
        end
        return "codegen"     if spin_err =~ /\bout\.c:\d+:\d+: *error:/
        return "unsupported" if spin_err =~ /cannot resolve call|undefined method/
        "build-error"
      end

      # behavior: true when a real --smoke drove the gem's API (→ `verified` on
      # match); false for the require-only default smoke (→ `loaded` on match —
      # it loaded+ran identically, but its logic wasn't exercised, so a silent
      # miscompile in that logic is still possible).
      def classify(ruby_ok, spin_ok, ruby_out, spin_out, spin_err, behavior:)
        unless ruby_ok
          # Smoke is broken under plain Ruby — can't draw a conclusion.
          return ["risky", ["smoke-error:cruby"]]
        end
        return ["rejected", ["build-or-run-error"] + failure_lines(spin_err)] unless spin_ok

        if ruby_out == spin_out
          [behavior ? "verified" : "loaded", []]
        else
          ["rejected", ["miscompile", "diff:#{first_diff(ruby_out, spin_out)}"]]
        end
      end

      # require_relative resolves against the harness's own dir (the gem root),
      # and Spinel inlines it — so this follows require_relative-split gems
      # natively. Plain `require "gem/part"` resolves through the `-I` root
      # run_spinel passes (see include_root).
      def harness_source(gem_name, dir, smoke, full = false)
        entry = entrypoint(gem_name, dir)
        body = smoke ? File.read(smoke) : %{puts "spinel-verify: loaded #{gem_name}"}
        src = +""
        if full
          # Entrypoint first (it sets up the module/autoload structure), then
          # every other lib file — forcing the autoload-masked surface to load
          # and compile. No rescue: this is the "do we actually know it works"
          # bar, so a dependency that won't load (e.g. Faraday/TLS) or a file
          # Spinel can't compile is a real failure, not something to swallow.
          # CRuby runs with -I lib, so a require that fails under CRuby too lands
          # as `risky` (gem isn't self-contained), distinct from a Spinel-only
          # `rejected`.
          lib_requires(dir, entry).each do |rel|
            src << %{require_relative "#{rel}"\n}
          end
        elsif entry
          src << %{require_relative "#{entry}"\n}
        end
        # A matching success marker alone cannot prove that the gem loaded.
        return nil if src.empty? && !smoke

        src << body << "\n"
        src
      end

      # Every gem-code .rb as require_relative-able paths (no extension),
      # entrypoint first, the rest sorted for determinism. Rubygems shape:
      # lib/**. Spin shape: <entry>.rb + <entry>/** — deliberately NOT the
      # whole root, which also holds test/, oracle/, examples/.
      def lib_requires(dir, entry)
        glob = if spin_shape?(dir) && entry
                 File.join(dir, entry, "**", "*.rb")
               else
                 File.join(dir, "lib", "**", "*.rb")
               end
        files = Dir[glob]
                .map { |f| f.sub(%r{\A#{Regexp.escape(dir)}/}, "").sub(/\.rb\z/, "") }
                .sort
        files.unshift(entry) if entry # already in `files`; uniq keeps it first
        files.uniq
      end

      # Spin package shape (matz/spinel docs/spin.md R2): spin.toml at the
      # root, and the require root IS the package root — <name>.rb beside a
      # <name>/ tree, no lib/. mirror-init and `spinel-compat port` both emit
      # this shape, so first-party packages (spinel_kit 0.3.0+, the mirrors)
      # arrive this way.
      def spin_shape?(dir)
        File.exist?(File.join(dir, "spin.toml"))
      end

      # The gem's conventional entry file. Spin shape: <name>.rb at the root
      # (spin names are underscored; try the dashed name's underscore form
      # too). Rubygems shape: lib/<gem>.rb, then the require path a dashed
      # name maps to (lib/<a>/<b>.rb for "a-b") — so dashed/nested gems
      # like opentelemetry-semantic_conventions actually load, instead of the
      # require-only smoke silently loading nothing and looking like it passed.
      def entrypoint(gem_name, dir)
        if spin_shape?(dir)
          [gem_name, gem_name.tr("-", "_")].uniq.each do |cand|
            return cand if File.exist?(File.join(dir, "#{cand}.rb"))
          end
          return nil
        end
        [gem_name, gem_name.tr("-", "/")].uniq.each do |cand|
          return "lib/#{cand}" if File.exist?(File.join(dir, "lib", "#{cand}.rb"))
        end
        nil
      end

      # Both sides get the gem's own require root (`-I`), so a gem's internal
      # plain `require "<gem>/part"` resolves the same way under CRuby and under
      # Spinel. Spinel used to get no such help, on the premise that it has no
      # load path; it has `-I`, and since 2026.11.29 a require it cannot find
      # raises LoadError when the program runs instead of being skipped, so
      # withholding the root rejected ~1,600 gems for our invocation alone.
      # Another gem's files are still not on the path: a gem that needs a
      # dependency fails under both and lands as `needs-dep`.
      def include_root(dir)
        spin_shape?(dir) ? dir : File.join(dir, "lib")
      end

      def run_ruby(file, dir)
        out, err, st = Open3.capture3("ruby", "-I", include_root(dir), file)
        [out, err, st.success?]
      end

      def resolve_rbs_root(dir, rbs)
        return nil if rbs.nil? || rbs == false
        return File.expand_path(rbs) if rbs.is_a?(String)
        sig = File.join(dir, "sig")
        Dir[File.join(sig, "**", "*.rbs")].empty? ? nil : sig
      end

      def run_spinel(file, rbs_root = nil, inc = nil)
        bin = file.sub(/\.rb$/, ".bin")
        args = [@engine.bin, file, "-o", bin]
        args += ["-I", inc] if inc && File.directory?(inc)
        args += ["--rbs", rbs_root] if rbs_root
        _, cerr, cst = Open3.capture3(*args)
        return ["", cerr, false] unless cst.success? && File.executable?(bin)

        out, err, st = Open3.capture3(bin)
        [out, (cerr + err), st.success?]
      ensure
        File.delete(bin) if bin && File.exist?(bin)
      end

      # The lines that say WHY the build/run failed. Besides C `error:`/`fatal`
      # lines, keep Spinel's own compile-time refusals (`spinel: <file>:<line>:
      # unsupported …`) — they carry no "error" word, so 21 of 25 rejections at
      # 2026.10.25 were recorded as a bare `build-or-run-error` with no cause.
      # The `N refusal(s), nothing written` trailer is a count, not a cause.
      def failure_lines(spin_err)
        spin_err.lines
                .select { |l| l =~ /error|fatal/i || l.start_with?("spinel: ") }
                .reject { |l| l =~ /\Aspinel: \d+ refusals?, nothing written/ }
                .first(2).map(&:strip)
      end

      def first_diff(a, b)
        al = a.lines
        bl = b.lines
        al.each_index do |i|
          return "L#{i + 1} cruby=#{al[i].inspect} spinel=#{bl[i].inspect}" if al[i] != bl[i]
        end
        "len #{al.size}!=#{bl.size}"
      end
    end
  end
end
