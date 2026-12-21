# Spinel gem-compatibility survey

- engine rev: `git:355f03cb/aarch64-linux`
- gems surveyed: **192038**
- compatible (clean+verified): **80350** (41.8%)  ·  risky: 27949  ·  rejected: 83739

## Candidate features — unresolved calls Spinel could learn

_Core/stdlib method calls only; metaprogramming and `require` excluded as known out-of-scope. The top is the real signal; the long tail is mostly calls unresolved only because their defining `require` wasn't followed._

| count | call |
|---|---|
| 31245 | `no-entrypoint` |
| 349 | `analyze-oom: spinel_analyze OOM/timeout, skipped (matz/spinel#1302)` |
| 239 | `hard:TracePoint` |
| 121 | `hard:set_trace_func` |
| 3 | `static-scan-truncated` |

Showing 5 of **5** distinct candidate calls (31957 occurrences).

## Blockers by category

| occurrences | category |
|---|---|
| 31957 | candidate core/stdlib calls (above) |
| 117398 | metaprogramming / reflection — out of scope |
| 239808 | no load path: `require` + `needs:` — probe limitation |
| 49062 | analyzer failed / timed out — compiler hardening |
| 2723 | C extensions — uncompilable |

## All blockers (top 100)

| count | reason | category |
|---|---|---|
| 48510 | `analyze-failed` | robustness |
| 34143 | `send` | metaprog |
| 31245 | `no-entrypoint` | call |
| 17382 | `define_method` | metaprog |
| 15938 | `class_eval` | metaprog |
| 15566 | `method_missing` | metaprog |
| 12049 | `instance_eval` | metaprog |
| 6144 | `binding` | metaprog |
| 5861 | `needs:nokogiri` | loadpath |
| 5410 | `eval` | metaprog |
| 5140 | `public_send` | metaprog |
| 4859 | `needs:open-uri` | loadpath |
| 4703 | `needs:faraday` | loadpath |
| 4110 | `needs:httparty` | loadpath |
| 3981 | `needs:active_support` | loadpath |
| 3264 | `needs:active_record` | loadpath |
| 3130 | `needs:thor` | loadpath |
| 2906 | `respond_to_missing` | metaprog |
| 2723 | `c-extension` | cext |
| 2178 | `needs:rails` | loadpath |
| 1887 | `needs:rest-client` | loadpath |
| 1755 | `needs:active_support/concern` | loadpath |
| 1568 | `objectspace` | metaprog |
| 1449 | `needs:colorize` | loadpath |
| 1445 | `needs:active_support/all` | loadpath |
| 1431 | `needs:pry` | loadpath |
| 1410 | `needs:active_support/core_ext` | loadpath |
| 1370 | `needs:multi_json` | loadpath |
| 1323 | `needs:active_support/inflector` | loadpath |
| 1284 | `needs:active_model` | loadpath |
| 1268 | `needs:rack` | loadpath |
| 1237 | `needs:faraday_middleware` | loadpath |
| 1205 | `needs:redis` | loadpath |
| 1152 | `const_missing` | metaprog |
| 1087 | `needs:rest_client` | loadpath |
| 1086 | `needs:hashie` | loadpath |
| 1031 | `needs:typhoeus` | loadpath |
| 1020 | `needs:zeitwerk` | loadpath |
| 883 | `needs:sinatra/base` | loadpath |
| 882 | `needs:addressable/uri` | loadpath |
| 831 | `needs:eventmachine` | loadpath |
| 804 | `needs:delegate` | loadpath |
| 775 | `needs:active_support/core_ext/string/inflections` | loadpath |
| 772 | `needs:builder` | loadpath |
| 760 | `needs:active_support/core_ext/object/blank` | loadpath |
| 744 | `needs:mechanize` | loadpath |
| 730 | `needs:omniauth-oauth2` | loadpath |
| 688 | `needs:rake` | loadpath |
| 669 | `needs:bundler/setup` | loadpath |
| 661 | `needs:i18n` | loadpath |
| 642 | `needs:faraday/multipart` | loadpath |
| 630 | `needs:haml` | loadpath |
| 629 | `needs:active_support/core_ext/hash` | loadpath |
| 601 | `needs:action_view` | loadpath |
| 598 | `needs:zip` | loadpath |
| 597 | `needs:hpricot` | loadpath |
| 582 | `needs:aws-sdk` | loadpath |
| 577 | `needs:concurrent` | loadpath |
| 575 | `needs:jwt` | loadpath |
| 566 | `needs:http` | loadpath |
| 566 | `needs:lita` | loadpath |
| 563 | `needs:google/apis/core/base_service` | loadpath |
| 563 | `needs:google/apis/core/hashable` | loadpath |
| 563 | `needs:google/apis/core/json_representation` | loadpath |
| 563 | `needs:google/apis/errors` | loadpath |
| 557 | `needs:aws-sdk-core` | loadpath |
| 555 | `needs:oj` | loadpath |
| 552 | `analyze-timeout` | robustness |
| 550 | `needs:mime/types` | loadpath |
| 538 | `needs:bundler` | loadpath |
| 536 | `needs:active_support/core_ext/hash/indifferent_access` | loadpath |
| 534 | `needs:active_support/core_ext/module/delegation` | loadpath |
| 531 | `needs:active_support/core_ext/string` | loadpath |
| 520 | `needs:jekyll` | loadpath |
| 516 | `needs:net/ssh` | loadpath |
| 511 | `needs:savon` | loadpath |
| 491 | `needs:rails/generators` | loadpath |
| 490 | `needs:sequel` | loadpath |
| 486 | `needs:git` | loadpath |
| 481 | `needs:aws-sigv4` | loadpath |
| 478 | `needs:oauth` | loadpath |
| 467 | `needs:action_controller` | loadpath |
| 464 | `needs:sinatra` | loadpath |
| 446 | `needs:devise` | loadpath |
| 446 | `needs:sass` | loadpath |
| 445 | `needs:octokit` | loadpath |
| 445 | `needs:tilt` | loadpath |
| 443 | `needs:aws-sdk-core/plugins/checksum_algorithm` | loadpath |
| 443 | `needs:aws-sdk-core/plugins/credentials_configuration` | loadpath |
| 443 | `needs:aws-sdk-core/plugins/defaults_mode` | loadpath |
| 443 | `needs:aws-sdk-core/plugins/global_configuration` | loadpath |
| 443 | `needs:aws-sdk-core/plugins/helpful_socket_errors` | loadpath |
| 443 | `needs:aws-sdk-core/plugins/http_checksum` | loadpath |
| 443 | `needs:aws-sdk-core/plugins/idempotency_token` | loadpath |
| 443 | `needs:aws-sdk-core/plugins/invocation_id` | loadpath |
| 443 | `needs:aws-sdk-core/plugins/jsonvalue_converter` | loadpath |
| 443 | `needs:aws-sdk-core/plugins/logging` | loadpath |
| 443 | `needs:aws-sdk-core/plugins/param_converter` | loadpath |
| 443 | `needs:aws-sdk-core/plugins/param_validator` | loadpath |
| 443 | `needs:aws-sdk-core/plugins/recursion_detection` | loadpath |
