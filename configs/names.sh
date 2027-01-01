#!/usr/bin/env bash
# names.sh: reads the modules or packages of one build, one on a line, and names each of our
# libraries that is in it twice, under the name it had at cplieger and under its new one. Go and
# npm take them for two libraries: types do not fit, and comparing errors fails without a word.
set -euo pipefail
sort -u | awk '
  function joined(into, parts,   n, i, part) {
    n = split(parts, part, " ")
    for (i = 1; i <= n; i++) layers[part[i]] = layers[part[i]] " " into
  }
  BEGIN {
    joined("core", "envx errcode filesafe jsonx keyenc keylock lifecycle masked pathinside ratelimit sealed secretscan slogx systembin textsafe urlform xmlx zipx")
    joined("outbound", "callgate httpcache httpclient proxyrule ssrf webhook webpush")
    joined("process", "health measure ownersock scheduler")
    joined("web", "callgate httpserver httpwire sse")
    joined("potence", "deadset")
    joined("accessdb", "access/accessdb")
    joined("accesswire", "access/accesswire")
    joined("forgewire", "forgeapi/forgewire")
    joined("mapread", "animap/mapread")
    joined("senechal", "web-terminal-engine web-terminal-server")
    joined("senechal-engine", "web-terminal-engine")
    joined("senechal-ui", "web-terminal-ui")
  }
  {
    name = $1
    sub(/\/v[0-9]+$/, "", name)
    if (sub(/^(github\.com\/cplieger\/(go\/)?|@cplieger\/)/, "", name)) {
      n = split(name in layers ? layers[name] : name, into, " ")
      for (i = 1; i <= n; i++) old[into[i]] = old[into[i]] " " $1
    } else if (sub(/^(go\.escarcelle\.dev|@escarcelle)\//, "", name)) {
      new[name] = $1
    }
  }
  END { for (name in new) if (name in old) { print new[name] " is in it as" old[name] " too"; twice = 1 } exit twice }'
