#!/usr/bin/env bash
# Tests configs/pack.sh with npm itself, configs/offers.sh with a compiler that only lists what
# a file says, and configs/npm.sh against a curl and an npm that only answer what a file says
# and write down how they were called.
set -uo pipefail
configs=$(cd -- "$(dirname -- "$0")/../../configs" && pwd)
root=$(mktemp -d)
trap 'rm -rf "$root"' EXIT
export HOME=$root npm_config_update_notifier=false GITHUB_SHA=0123456789abcdef PATIENCE=0
failures=0
is() { # is <label> <what came> <what has to come>
  if [ "$2" = "$3" ]; then printf '  PASS  %s\n' "$1"; else
    printf '  FAIL  %s\n%s\n  not\n%s\n' "$1" "$2" "$3"
    failures=$((failures + 1))
  fi
}
holds() { # holds <label> <text> <part of it>
  case $2 in *"$3"*) is "$1" 1 1 ;; *) is "$1" "$2" "...$3..." ;; esac
}

# --- pack.sh
mkdir -p "$root/p/src" && cd "$root/p" || exit 1
echo 1 | tee src/a.ts src/b.ts LICENSE NOTICE >/dev/null
package() { # package <fields>
  printf '{"name": "@o/r", "version": "0.0.0", "files": ["src/", "LICENSE", "NOTICE"], "scripts": {"prepack": "echo said"}, %s}' "$1" >package.json
}
package '"exports": {".": {"types": "./src/a.ts", "default": "./src/b.ts"}, "./*": "./src/*.ts", "./inner/*": null}'
out=$(bash "$configs/pack.sh" "$root/good" 2>"$root/err") && code=0 || code=$?
is 'a whole package is packed' "$code $out" '0 '
is 'its files are in it' "$(tar -tzf "$root/good/package.tgz" | LC_ALL=C sort | xargs)" 'package/LICENSE package/NOTICE package/package.json package/src/a.ts package/src/b.ts'
package '"main": "lib/a.js", "exports": {".": "./src/a.js", "./css/*": "./css/*.css"}, "bin": {"r": "bin/r.js"}'
rm NOTICE
out=$(bash "$configs/pack.sh" "$root/bad" 2>/dev/null) && code=0 || code=$?
is 'what is missing is named' "$code $out" '1 ::error file=package.json::What npm would publish lacks NOTICE lib/a.js ./src/a.js ./css/*.css bin/r.js'

# --- offers.sh
mkdir -p "$root/o/node_modules/.bin" "$root/o/src" && cd "$root/o" || exit 1
echo '{}' >tsconfig.json
cat >node_modules/.bin/tsc <<'STUB'
#!/usr/bin/env bash
[ "$1 $3" = '-p --explainFiles' ] || exit 9
cp "$2" ../asked.json
cat ../said
exit "$(cat ../code)"
STUB
chmod +x node_modules/.bin/tsc
offers() { # offers <files in the package>: what it says and its exit code
  rm -rf ../t && mkdir -p ../t/package/src
  for f in "$@"; do echo 1 >"../t/package/$f"; done
  tar -czf ../o.tgz -C ../t package
  bash "$configs/offers.sh" ../o.tgz 2>&1 | sed 's/^::error file=package.json:://'
  echo "code ${PIPESTATUS[0]}"
}
echo '{"name": "@o/r", "exports": {".": "./src/a.ts", "./*": "./src/x-*", "./s.css": "./s.css"}, "peerDependencies": {"@o/p": "1"}}' >package.json
echo 0 >../code
cat >../said <<'EOF'
node_modules/@typescript/native/lib/lib.d.ts
   Default library for target 'es2025'
src/a.ts
   Matched by include pattern in tsconfig.json
src/b.ts
   Imported via "./b.js" from file 'src/a.ts'
src/x-1.ts
   Part of 'files' list in tsconfig.json
node_modules/@o/p/src/i.ts
   Imported via "@o/p/i" from file 'src/a.ts' with packageId '@o/p/src/i.ts@1.0.0'
node_modules/behind/i.d.ts
   Imported via "behind" from file 'node_modules/@o/p/src/i.ts'
EOF
is 'what it offers needs what it holds' "$(offers src/a.ts src/b.ts src/x-1.ts s.css)" 'code 0'
is 'the compiler is asked for what it offers' "$(jq -c '[.files[] | sub(".*/src/"; "")], .compilerOptions.types' ../asked.json | xargs)" '[a.ts,x-1.ts] []'
is 'a file too many' "$(offers src/a.ts src/b.ts src/x-1.ts src/help.ts)" $'These files are packed, and nothing it offers needs them. Leave them out by "files": src/help.ts\ncode 1'
is 'a file too few' "$(offers src/a.ts src/x-1.ts)" $'These files are needed and not packed: src/b.ts\ncode 1'
cp ../said ../before
printf '../shared/u.ts\n   Imported via "../../shared/u.js" from file "x"\n' >>../said
is 'a file from outside of it' "$(offers src/a.ts src/b.ts src/x-1.ts)" $'These files are needed and not packed: ../shared/u.ts\ncode 1'
cp ../before ../said
printf "%s\n" 'node_modules/vite/index.d.ts' "   Imported via \"vite/client\" from file 'src/b.ts'" >>../said
is 'a package it does not name' "$(offers src/a.ts src/b.ts src/x-1.ts)" $'It uses these packages and names them neither in dependencies nor in peerDependencies: vite\ncode 1'
echo 2 >../code
echo "src/a.ts(1,1): error TS2307: Cannot find module" >../said
holds 'what does not compile is named' "$(offers src/a.ts)" 'error TS2307'
echo '{"name": "@o/r", "exports": {".": "./index.js"}}' >package.json
is 'a package without TypeScript has nothing to compile' "$(offers index.js)" 'code 0'
echo '{"name": "@o/r", "main": "./src/a.ts"}' >package.json
is 'one that says nothing of what it offers' "$(offers src/a.ts)" $'It has no "exports", so nobody can tell what it offers\ncode 1'

# --- npm.sh
mkdir "$root/bin"
cat >"$root/bin/curl" <<'STUB'
#!/usr/bin/env bash
# Each line of $ANSWERS: end of an address, status, body.
for a; do last=$a; done
while [ $# -gt 0 ]; do [ "$1" != -o ] || out=$2; shift; done
while read -r end status body; do
  case $last in *"$end") printf '%s' "$body" >"$out"; printf '%s' "$status"; exit 0 ;; esac
done <"$ANSWERS"
exit 7
STUB
cat >"$root/bin/npm" <<'STUB'
#!/usr/bin/env bash
echo "$*" >>"$CALLS"
[ -z "${SHOWS:-}" ] || printf '%s\n' "$SHOWS" >"$ANSWERS"
tar -xzOf "$2" package/package.json | jq -c '[.name, .version, .gitHead]' >>"$CALLS"
STUB
chmod +x "$root/bin/curl" "$root/bin/npm"
export ANSWERS=$root/answers CALLS=$root/calls
mkdir -p "$root/made/web" && cp "$root/good/package.tgz" "$root/made/web/"
send() { # send <answers> [tag]: the rest is in out, code and calls
  printf '%s\n' "$1" >"$ANSWERS"
  : >"$CALLS"
  rm -rf "$root/sent"
  out=$(PATH=$root/bin:$PATH PACKAGES='[{"dir":"web","name":"@o/r","version":"1.0.0-dev.2","tag":"'"${2:-dev}"'"}]' bash "$configs/npm.sh" "$root/made" "$root/sent" 2>&1) && code=0 || code=$?
  calls=$(cat "$CALLS")
}
send $'@o%2fr/1.0.0-dev.2 404 {}\n@o%2fr 200 {}'
is 'a new version is sent' "$code $calls" '0 publish ./o-r-1.0.0-dev.2.tgz --registry https://registry.npmjs.org --access public --tag dev --ignore-scripts
["@o/r","1.0.0-dev.2","0123456789abcdef"]'
holds 'npm not showing it is told' "$out" '::warning title=Not seen on npm yet::npm took @o%2fr/1.0.0-dev.2'
is 'and nothing else in it changes' "$(tar -tzf "$root/sent/o-r-1.0.0-dev.2.tgz" | grep -v '/$' | xargs)" 'package/LICENSE package/NOTICE package/package.json package/src/a.ts package/src/b.ts'
SHOWS='@o%2fr/1.0.0-dev.2 200 {}' send $'@o%2fr/1.0.0-dev.2 404 {}\n@o%2fr 200 {}'
case $out in *Warn* | *warning*) is 'one npm shows is done' "$out" '' ;; *) is 'one npm shows is done' "$code" 0 ;; esac
sum=sha512-$(printf there | openssl dgst -sha512 -binary | base64 -w0)
send "@o%2fr/1.0.0-dev.2 200 {\"gitHead\":\"0123456789abcdef\",\"dist\":{\"tarball\":\"https://x/r.tgz\",\"integrity\":\"$sum\"}}
https://x/r.tgz 200 there"
is 'one that is there is not sent again' "$code$calls" 0
is 'and lies ready for the page' "$(cat "$root/sent/o-r-1.0.0-dev.2.tgz")" there
send "@o%2fr/1.0.0-dev.2 200 {\"gitHead\":\"0123456789abcdef\",\"dist\":{\"tarball\":\"https://x/r.tgz\",\"integrity\":\"$sum\"}}
https://x/r.tgz 200 other"
is 'another file under its number ends the run' "$code$calls" 1
send '@o%2fr/1.0.0-dev.2 200 {"gitHead":"another"}'
is 'one of another commit ends the run' "$code$calls" 1
holds 'and is named' "$out" 'made from another commit (another)'
send $'@o%2fr/1.0.0-dev.2 404 {}\n@o%2fr 404 {}'
is 'a package that npm does not know is left out' "$code$calls" 0
holds 'and is named' "$out" '::warning title=Not on npm::@o/r'
send $'@o%2fr/1.0.0-dev.2 404 {}\n@o%2fr 404 {}' latest
is 'but not of a stable version' "$code$calls" 1
holds 'and that is an error' "$out" '::error title=Not on npm::@o/r'
send '@o%2fr/1.0.0-dev.2 503 down'
is 'no answer ends the run' "$code$calls" 1
send $'@o%2fr/1.0.0-dev.2 404 {}\n@o%2fr 503 down'
is 'no second answer ends it too' "$code$calls" 1

# What a hijacked tool could pack.
new=$'@o%2fr/1.0.0-dev.2 404 {}\n@o%2fr 200 {}'
mkdir -p "$root/bad/package" && cd "$root/bad" || exit 1
echo safe >"$root/outside"
pack() { tar -czf "$root/made/web/package.tgz" "$@"; }
echo '{"name": "@o/r", "publishConfig": {"registry": "https://x/", "tag": "latest"}, "tag": "latest"}' >package/package.json
pack package/package.json
send "$new"
is 'its own wishes for the registry go' "$code $(tar -xzOf "$root/sent/o-r-1.0.0-dev.2.tgz" package/package.json | jq -c 'keys')" '0 ["gitHead","name","version"]'

# --- a page that needs the engine of the same run
mkdir -p "$root/made/page"
echo '{"name": "@o/page", "dependencies": {"@x/y": "1.0.0"}, "peerDependencies": {"@o/r": "0.0.0", "z": "^2"}, "devDependencies": {"@o/r": "file:../web"}}' >package/package.json
tar -czf "$root/made/page/package.tgz" package/package.json
echo '{"name": "@o/r"}' >package/package.json
pack package/package.json
both() { # both <answers> [tag]
  printf '%s\n' "$1" >"$ANSWERS"
  : >"$CALLS"
  rm -rf "$root/sent"
  out=$(PATH=$root/bin:$PATH PACKAGES='[{"dir":"page","name":"@o/page","version":"1.0.0-dev.2","tag":"'"${2:-dev}"'"},{"dir":"web","name":"@o/r","version":"1.0.0-dev.2","tag":"'"${2:-dev}"'"}]' bash "$configs/npm.sh" "$root/made" "$root/sent" 2>&1) && code=0 || code=$?
  calls=$(grep '^\[' "$CALLS" | jq -r '.[0]' | xargs)
}
there=$'@o%2fpage/1.0.0-dev.2 404 {}\n@o%2fpage 200 {}\n@o%2fr/1.0.0-dev.2 404 {}\n'
both "$there@o%2fr 200 {}"
is 'the one that is needed goes first' "$code $calls" '0 @o/r @o/page'
is 'and is asked for by its number' "$(tar -xzOf "$root/sent/o-page-1.0.0-dev.2.tgz" package/package.json | jq -c '[.dependencies, .peerDependencies]')" '[{"@x/y":"1.0.0"},{"@o/r":"1.0.0-dev.2","z":"^2"}]'
sum=sha512-$(printf there | openssl dgst -sha512 -binary | base64 -w0)
both "@o%2fpage/1.0.0-dev.2 404 {}
@o%2fpage 200 {}
@o%2fr/1.0.0-dev.2 200 {\"gitHead\":\"0123456789abcdef\",\"dist\":{\"tarball\":\"https://x/r.tgz\",\"integrity\":\"$sum\"}}
https://x/r.tgz 200 there"
is 'a second start sends only what is missing' "$code $calls $(tar -xzOf "$root/sent/o-page-1.0.0-dev.2.tgz" package/package.json | jq -r '.peerDependencies["@o/r"]')" '0 @o/page 1.0.0-dev.2'
both "$there@o%2fr 404 {}"
is 'without the one it needs it stays out' "$code $calls" '0 '
holds 'and that is told' "$out" '::warning title=Left out::@o/page'
both "$there@o%2fr 404 {}" latest
is 'a stable version ends there' "$code $calls" '1 '
ln -s "$root/outside" numbered
pack numbered package/package.json
send "$new"
is 'a link is refused' "$code$calls" 1
ln -s "$root" package/there
pack package/there package/package.json
send "$new"
is 'also inside the package' "$code$calls" 1
is 'and nothing outside changes' "$(cat "$root/outside")" safe
echo '{"name": "@o/another"}' >package/package.json
pack package/package.json
send "$new"
is 'another name is refused' "$code$calls" 1

[ "$failures" = 0 ] || {
  echo "$failures failed"
  exit 1
}
