package main

import (
	"fmt"
	"net/http"
	"net/http/httptest"
	"slices"
	"strings"
	"testing"
)

// npmHas stands in for npm. It has these packages and versions, and answers otherwise
// for any other.
func npmHas(t *testing.T, otherwise int, has ...string) {
	t.Helper()
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if !slices.Contains(has, strings.TrimPrefix(r.URL.Path, "/")) {
			w.WriteHeader(otherwise)
		}
	}))
	t.Cleanup(server.Close)
	address, wait := npmjs, pause
	t.Cleanup(func() { npmjs, pause = address, wait })
	npmjs, pause = server.URL+"/", 0
}

const lib = `{"name": "@o/r", "repository": {"url": "git+https://github.com/o/r.git"}}`

// npm is the answer for test versions, with the packages that go out: folder, name, version.
func npm(tags string, packages ...string) string { return with(numbers(tags, ""), "dev", packages...) }

func with(answer, name string, packages ...string) string {
	var all []string
	for i := 0; i < len(packages); i += 3 {
		all = append(all, fmt.Sprintf(`{"dir":%q,"name":%q,"version":%q,"tag":%q}`, packages[i], packages[i+1], packages[i+2], name))
	}
	answer = strings.Replace(answer, "packages=[]", "packages=["+strings.Join(all, ",")+"]", 1)
	return strings.Replace(answer, "work=false", "work=true", 1)
}

func TestAPackageGoesOutWithTheModuleAroundIt(t *testing.T) {
	h := newHistory(t)
	h.commit("sse/go.mod", root, "sse/a.go", "package a", "sse/web/go.mod", nested, "sse/web/package.json", `{"name": "@o/sse"}`, "sse/web/src/a.ts", "1",
		"core/go.mod", "module example.com/core\n", "core/a.go", "package core")
	h.want(npm(`["core/v1.0.0-dev.1","sse/v1.0.0-dev.1"]`, "sse/web", "@o/sse", "1.0.0-dev.1"), "number", dev)
	h.git("tag", "sse/v1.0.0-dev.1")
	h.git("tag", "core/v1.0.0-dev.1")
	h.want(npm("[]", "sse/web", "@o/sse", "1.0.0-dev.1"), "number", dev) // started again

	for file, comes := range map[string]bool{
		"sse/web/src/a.ts": true, "sse/a.go": true, "sse/web/src/a.test.ts": false, "sse/web/package-lock.json": false, "sse/web/README.md": false, "core/a.go": false,
	} {
		h.git("checkout", "-q", "sse/v1.0.0-dev.1")
		h.commit(file, "2")
		got, err := h.run("number", dev)
		if err != nil || strings.Contains(got, `"sse/v1.0.0-dev.2"`) != comes || strings.Contains(got, `"version":"1.0.0-dev.2"`) != comes {
			t.Errorf("after a change to %s: %v\n%s", file, err, got)
		}
	}
}

func TestAPackageGoesOutWithTheImage(t *testing.T) {
	h := newHistory(t)
	h.commit("go.mod", root, "a.go", "1", "Dockerfile", "1", "page/package.json", `{"name": "@o/page"}`, "static-src/package.json", `{"name": "own", "private": true}`)
	h.want(with(numbers(`["v1.0.0-dev.1"]`, "v1.0.0-dev.1"), "dev", "page", "@o/page", "1.0.0-dev.1"), "number", dev)
}

func TestAPackageThatStandsAloneHasNumbersOfItsOwn(t *testing.T) {
	h := newHistory(t)
	h.commit("package.json", lib, "src/a.ts", "1", "pages/package.json", `{"name": "@o/pages"}`, "pages/a.ts", "1", "testdata/x/package.json", `{"name": "x"}`)
	h.want(npm(`["v1.0.0-dev.1","pages/v1.0.0-dev.1"]`, ".", "@o/r", "1.0.0-dev.1", "pages", "@o/pages", "1.0.0-dev.1"), "number", dev)
	h.git("tag", "v1.0.0-dev.1")
	h.git("tag", "pages/v1.0.0-dev.1")
	h.commit("pages/a.ts", "2")
	h.want(npm(`["pages/v1.0.0-dev.2"]`, "pages", "@o/pages", "1.0.0-dev.2"), "number", dev)
	h.git("checkout", "-q", "v1.0.0-dev.1")
	h.commit("src/a.ts", "2")
	h.want(npm(`["v1.0.0-dev.2"]`, ".", "@o/r", "1.0.0-dev.2"), "number", dev)
	h.want(npm(`["v2.0.0-dev.1"]`, ".", "@o/r", "2.0.0-dev.1"), "number", "-start", "2.0.0", dev)
}

func TestAPackageInARepositoryOfWorkflowsDoesNotCountForTheWhole(t *testing.T) {
	h := newHistory(t)
	h.commit(".github/workflows/a.yaml", "1", "tool/go.mod", "module tool\n", "tool/a.go", "package main", "packages/p/package.json", `{"name": "@o/p"}`)
	h.want(npm(`["v1.0.0-dev.1","packages/p/v1.0.0-dev.1"]`, "packages/p", "@o/p", "1.0.0-dev.1"), "number", dev)
	h.git("tag", "v1.0.0-dev.1")
	h.git("tag", "packages/p/v1.0.0-dev.1")
	h.commit("packages/p/a.js", "1")
	h.want(npm(`["packages/p/v1.0.0-dev.2"]`, "packages/p", "@o/p", "1.0.0-dev.2"), "number", dev)
	h.git("checkout", "-q", "v1.0.0-dev.1")
	h.commit("tool/a.go", "package main\n")
	h.want(npm(`["v1.0.0-dev.2"]`), "number", dev)
}

func TestTheHighestStableVersionIsTheLatestOnNpm(t *testing.T) {
	h := newHistory(t)
	h.commit("sub/package.json", `{"name": "@o/sub"}`, "sub/a.ts", "1")
	h.git("tag", "sub/v1.0.0-dev.1")
	h.git("tag", "sub/v1.0.0")
	h.want(with(stable("[]", "", "", "", "sub/v1.0.0", "", false), "latest", "sub", "@o/sub", "1.0.0"), "number", "refs/tags/sub/v1.0.0")
	h.git("branch", "old")
	h.commit("sub/a.ts", "2")
	h.git("tag", "sub/v1.1.0-dev.1")
	h.git("tag", "sub/v1.1.0")
	h.git("checkout", "-q", "old")
	h.want(with(stable("[]", "", "", "", "sub/v1.0.0", "", false), "release-1.0", "sub", "@o/sub", "1.0.0"), "number", "refs/tags/sub/v1.0.0")

	h.git("checkout", "-q", "dev")
	h.commit("sub/package.json", `{"name": "@o/sub", "dependencies": {"x": "2"}}`)
	h.want(with(stable(`["sub/v1.1.1"]`, "", "", "", "sub/v1.1.1", "sub/v1.1.0", false), "latest", "sub", "@o/sub", "1.1.1"), "number", "refs/heads/release/sub/1.1")
	h.git("tag", "sub/v1.1.1")
	h.commit("sub/package-lock.json", "2")
	h.want(numbers("[]", ""), "number", "refs/heads/release/sub/1.1")
}

func TestAVersionThatNpmLacksIsMadeUpFor(t *testing.T) {
	h := newHistory(t)
	h.commit("go.mod", "module example.com/top\n", "a.go", "1", "sse/go.mod", root, "sse/a.go", "package a", "sse/web/go.mod", nested, "sse/web/package.json", `{"name": "@o/sse"}`)
	h.git("tag", "v1.0.0-dev.1")
	h.git("tag", "sse/v1.0.0-dev.1")
	h.commit("a.go", "2")
	h.git("tag", "v1.0.0-dev.2")

	for name, c := range map[string]struct {
		has  []string
		want string
	}{
		"npm has it":                 {[]string{"@o/sse", "@o/sse/1.0.0-dev.1"}, numbers("[]", "")},
		"npm lacks it":               {[]string{"@o/sse"}, npm(`["sse/v1.0.0-dev.2"]`, "sse/web", "@o/sse", "1.0.0-dev.2")},
		"npm does not know its name": {nil, numbers("[]", "")},
	} {
		t.Run(name, func(t *testing.T) {
			npmHas(t, http.StatusNotFound, c.has...)
			h.t = t
			h.want(c.want, "number", dev)
		})
	}
	h.t = t
	npmHas(t, http.StatusBadGateway)
	h.want(numbers("[]", ""), "number", dev) // what has nothing to do with npm goes on

	// Once is enough, unless somebody asks.
	npmHas(t, http.StatusNotFound, "@o/sse")
	h.git("tag", "sse/v1.0.0-dev.2")
	h.commit("README.md", "1")
	h.want(numbers("[]", ""), "number", dev)
	h.want(npm(`["sse/v1.0.0-dev.3"]`, "sse/web", "@o/sse", "1.0.0-dev.3"), "number", "-rebuild", dev)
	h.commit("sse/a.go", "package a\n")
	h.git("tag", "sse/v1.0.0-dev.3")
	h.commit("README.md", "2")
	h.want(npm(`["sse/v1.0.0-dev.4"]`, "sse/web", "@o/sse", "1.0.0-dev.4"), "number", dev)

	// A stable version is on its way by itself.
	h.git("tag", "sse/v1.0.0")
	h.want(numbers("[]", ""), "number", dev)
}

func TestOnlyWhatReachesSomebodyMakesANumber(t *testing.T) {
	h := newHistory(t)
	const start = `{"name": "@o/r", "dependencies": {"a": "1"}, "devDependencies": {"b": "1"}, "overrides": {"b": "1"}}`
	h.commit("package.json", start, "package-lock.json", "1", "pages/package.json", `{"name": "@o/pages", "scripts": {"prepack": "tsc"}, "devDependencies": {"b": "1"}}`, "pages/package-lock.json", "1")
	h.git("tag", "v1.0.0-dev.1")
	h.git("tag", "pages/v1.0.0-dev.1")
	for name, c := range map[string]struct{ file, text, tags string }{
		"a tool of a package that is source": {"package.json", strings.ReplaceAll(start, `"b": "1"`, `"b": "2"`), "[]"},
		"its lock file":                      {"package-lock.json", "2", "[]"},
		"what it needs":                      {"package.json", strings.Replace(start, `"a": "1"`, `"a": "2"`, 1), `["v1.0.0-dev.2"]`},
		"a tool of a package that is built":  {"pages/package.json", `{"name": "@o/pages", "scripts": {"prepack": "tsc"}, "devDependencies": {"b": "2"}}`, `["pages/v1.0.0-dev.2"]`},
		"the lock file of one that is built": {"pages/package-lock.json", "2", `["pages/v1.0.0-dev.2"]`},
		"a text":                             {"README.md", "2", "[]"},
	} {
		h.git("checkout", "-q", "v1.0.0-dev.1")
		h.commit(c.file, c.text)
		if got, err := h.run("number", dev); err != nil || !strings.HasPrefix(got, "tags="+c.tags+"\n") {
			t.Errorf("%s: %v, %q; want %s", name, err, got, c.tags)
		}
	}
}

func TestReleaseWaitsForAPackageNpmDoesNotKnow(t *testing.T) {
	s := newShelf(t)
	s.commit("go.mod", root, "a.go", "1", "web/package.json", `{"name": "@o/r"}`)
	s.git("tag", "v1.0.0-dev.1")
	if err := s.release("v1.0.0"); err == nil || !strings.HasPrefix(err.Error(), "@o/r is not on npm yet") || s.refs() != "" {
		t.Errorf("%v, origin holds %q", err, s.refs())
	}
	npmHas(t, http.StatusNotFound, "@o/r")
	if err := s.release("v1.0.0"); err != nil {
		t.Error(err)
	}
}

func TestAPackageThatCannotBeReadStopsTheRun(t *testing.T) {
	h := newHistory(t)
	h.commit("package.json", "{")
	h.refused("a broken package.json", "number", dev)
}
