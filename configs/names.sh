#!/usr/bin/env bash
# names.sh: reads the modules or packages of one build, one on a line, and names each of our
# libraries that is in it twice, under the name it had at cplieger and under its new one. Go and
# npm take them for two libraries: types do not fit, and comparing errors fails without a word.
set -euo pipefail
sort -u | awk '
  BEGIN {
    # What was joined, as <layer>: <its parts>.
    split("outbound: httpclient httpcache ssrf proxyrule webpush webhook callgate; process: health measure ownersock scheduler; web: httpserver httpwire sse; core: keyenc; senechal/engine: web-terminal-engine; senechal/ui: web-terminal-ui; potence: deadset", layers, "; ")
    for (i in layers) {
      n = split(layers[i], parts, /:? /)
      for (j = 2; j <= n; j++) layer[parts[j]] = parts[1]
    }
  }
  {
    name = $1
    sub(/\/v[0-9]+$/, "", name)
    if (sub(/^(github\.com\/cplieger\/(go\/)?|@cplieger\/)/, "", name)) {
      if (name in layer) name = layer[name]
      old[name] = old[name] " " $1
    } else if (sub(/^(go\.escarcelle\.dev|@escarcelle)\//, "", name)) new[name] = $1
  }
  END { for (name in new) if (name in old) { print new[name] " is in it as" old[name] " too"; twice = 1 } exit twice }'
