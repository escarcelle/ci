#!/usr/bin/env bash
# Tests configs/names.sh.
set -uo pipefail
subject=$(cd -- "$(dirname -- "$0")/../../configs" && pwd)/names.sh
failures=0
is() { # is <label> <names, a space between> <what it has to say, empty for nothing>
  local out code want=0
  out=$(tr ' ' '\n' <<<"$2" | bash "$subject") && code=0 || code=$?
  [ -z "$3" ] || want=1
  if [ "$out" = "$3" ] && [ "$code" = "$want" ]; then printf '  PASS  %s\n' "$1"; else
    printf '  FAIL  %s: %s, %s\n' "$1" "$code" "$out"
    failures=$((failures + 1))
  fi
}
is 'all old' 'github.com/cplieger/go/core github.com/cplieger/go/httpclient/v2 github.com/cplieger/forgeapi/v3' ''
is 'all new' 'go.escarcelle.dev/core go.escarcelle.dev/outbound go.escarcelle.dev/forgeapi' ''
is 'a new one beside old ones of another kind' 'go.escarcelle.dev/jellyapi github.com/cplieger/go/core github.com/cplieger/langtag/v3 golang.org/x/net' ''
is 'the same twice' 'github.com/cplieger/go/core go.escarcelle.dev/core' 'go.escarcelle.dev/core is in it as github.com/cplieger/go/core too'
is 'a part of a joined one' 'github.com/cplieger/go/httpclient/v2 github.com/cplieger/go/ssrf/v2 go.escarcelle.dev/outbound' 'go.escarcelle.dev/outbound is in it as github.com/cplieger/go/httpclient/v2 github.com/cplieger/go/ssrf/v2 too'
is 'an own repository' 'github.com/cplieger/forgeapi/v3 go.escarcelle.dev/forgeapi' 'go.escarcelle.dev/forgeapi is in it as github.com/cplieger/forgeapi/v3 too'
is 'npm' '@cplieger/sse @cplieger/reactive @escarcelle/web' '@escarcelle/web is in it as @cplieger/sse too'
is 'a module below another' 'github.com/cplieger/animap/mapread go.escarcelle.dev/animap/mapread' 'go.escarcelle.dev/animap/mapread is in it as github.com/cplieger/animap/mapread too'
is 'nothing' '' ''
[ "$failures" = 0 ]
