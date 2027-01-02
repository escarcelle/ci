package main

import (
	"fmt"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
)

// history is a throwaway git repository.
type history struct {
	t   *testing.T
	dir string
}

func newHistory(t *testing.T) history {
	t.Helper()
	npmHas(t, http.StatusNotFound)
	h := history{t, t.TempDir()}
	h.git("init", "-q", "-b", "dev")
	return h
}

func (h history) git(args ...string) string {
	h.t.Helper()
	cmd := exec.Command("git", append([]string{"-c", "user.name=t", "-c", "user.email=t@example.com"}, args...)...)
	cmd.Dir = h.dir
	cmd.Env = append(os.Environ(), "GIT_CONFIG_GLOBAL=/dev/null", "GIT_CONFIG_SYSTEM=/dev/null")
	b, err := cmd.CombinedOutput()
	if err != nil {
		h.t.Fatalf("git %v: %v\n%s", args, err, b)
	}
	return strings.TrimSpace(string(b))
}

// commit writes files (name, content, ...) and returns the new commit.
func (h history) commit(files ...string) string {
	h.t.Helper()
	for i := 0; i < len(files); i += 2 {
		p := filepath.Join(h.dir, files[i])
		if err := os.MkdirAll(filepath.Dir(p), 0o755); err != nil {
			h.t.Fatal(err)
		}
		if err := os.WriteFile(p, []byte(files[i+1]), 0o600); err != nil {
			h.t.Fatal(err)
		}
	}
	h.git("add", "-A")
	h.git("commit", "-q", "-m", "x")
	return h.git("rev-parse", "HEAD")
}

func (h history) run(args ...string) (string, error) {
	h.t.Helper()
	h.t.Chdir(h.dir)
	var b strings.Builder
	err := run(args, &b)
	return b.String(), err
}

func (h history) want(want string, args ...string) {
	h.t.Helper()
	got, err := h.run(args...)
	if err != nil || got != want {
		h.t.Errorf("citool %v = %q, %v; want %q", args, got, err, want)
	}
}

// outOfTheWay expects that version is named as in the way, and renames it.
func (h history) outOfTheWay(version string) {
	h.t.Helper()
	if _, err := h.run("number", dev); err == nil || !strings.Contains(err.Error(), "to legacy/"+version+" ") {
		h.t.Errorf("%s is not named: %v", version, err)
	}
	h.git("tag", "legacy/"+version, version)
	h.git("tag", "-d", version)
}

// numbers is the answer for test versions.
func numbers(tags, image string) string {
	names := ""
	if image != "" {
		names = "dev"
	}
	return "tags=" + tags + "\nimage=" + image + "\nnames=" + names + "\nfrom=\nstable=\nprevious=\nlatest=false\n" + work(tags, image, "", "")
}

// work is the end of every answer: no package for npm, is an image to be built, is there
// anything to do.
func work(tags, image, from, stable string) string {
	return fmt.Sprintf("packages=[]\nbuild=%t\nwork=%t\n", image != "" && from == "", tags != "[]" || image != "" || stable != "")
}

const (
	root   = "module example.com/lib\n"
	nested = "module example.com/lib/sub\n"
)

func TestAModuleWithoutGoIsOnlyABorder(t *testing.T) {
	h := newHistory(t)
	h.commit("sse/go.mod", root, "sse/a.go", "package a", "sse/web/go.mod", nested, "sse/web/a.ts", "1")
	h.want("modules=[\"sse\"]\nsystems=[]\nweb=[]\nunused=[\"sse\"]\nimage=false\nshell=false\nalerts=false\ntexts=false\n", "plan")
	h.want(numbers(`["sse/v1.0.0-dev.1"]`, ""), "number", dev)
	h.git("tag", "sse/v1.0.0-dev.1")
	h.commit("sse/web/a.ts", "2") // no file of the module around it
	h.want(numbers("[]", ""), "number", dev)

	// An image holds it all the same.
	h = newHistory(t)
	h.commit("go.mod", root, "a.go", "package a", "Dockerfile", "1", "static-src/go.mod", nested, "static-src/a.ts", "1")
	h.git("tag", "v1.0.0-dev.1")
	h.commit("static-src/a.ts", "2")
	h.want(numbers(`["v1.0.0-dev.2"]`, "v1.0.0-dev.2"), "number", dev)
}

func TestNumberCountsATextThatAProgramCarries(t *testing.T) {
	h := newHistory(t)
	h.commit("go.mod", root, "a.go", "package a\n\n//go:embed manual.md help/*.md\nvar f embed.FS\n\nvar (\n\t//go:embed all:pages\n\tp embed.FS\n)\n",
		"b_test.go", "package a\n\n//go:embed notes.md\nvar g embed.FS\n",
		"manual.md", "1", "help/a.md", "1", "pages/deep/x.md", "1", "notes.md", "1", "README.md", "1", "help/deep/y.md", "1")
	h.git("tag", "v1.0.0-dev.1")
	for f, want := range map[string]string{
		"manual.md": `["v1.0.0-dev.2"]`, "help/a.md": `["v1.0.0-dev.2"]`, "pages/deep/x.md": `["v1.0.0-dev.2"]`,
		"notes.md": "[]", "README.md": "[]", "help/deep/y.md": "[]",
	} {
		h.git("checkout", "-q", "v1.0.0-dev.1")
		h.commit(f, "2")
		h.want(numbers(want, ""), "number", dev)
	}
}

func TestPlanChecksOnlyWhatAChangeTouches(t *testing.T) {
	h := newHistory(t)
	base := h.commit("go.mod", root, "a.go", "1", "sub/go.mod", nested, "sub/b.go", "1", "Dockerfile", "1", "run.sh", "1")
	h.want("modules=[\".\",\"sub\"]\nsystems=[]\nweb=[]\nunused=[\".\",\"sub\"]\nimage=true\nshell=true\nalerts=false\ntexts=false\n", "plan")

	c := h.commit("sub/b.go", "2")
	h.want("modules=[\"sub\"]\nsystems=[]\nweb=[]\nunused=[\"sub\"]\nimage=true\nshell=false\nalerts=false\ntexts=false\n", "plan", "-base", base)
	d := h.commit("README.md", "2")
	h.want("modules=[\".\"]\nsystems=[]\nweb=[]\nunused=[\".\"]\nimage=false\nshell=false\nalerts=false\ntexts=true\n", "plan", "-base", c)
	e := h.commit(".github/workflows/ci.yaml", "1")
	h.want("modules=[\".\",\"sub\"]\nsystems=[]\nweb=[]\nunused=[\".\",\"sub\"]\nimage=true\nshell=true\nalerts=false\ntexts=true\n", "plan", "-base", d)
	h.commit("sub/deep/go.mod", "module example.com/lib/sub/deep\n", "sub/deep/c.go", "1")
	h.want("modules=[\".\",\"sub/deep\",\"sub\"]\nsystems=[]\nweb=[]\nunused=[\".\",\"sub/deep\",\"sub\"]\nimage=true\nshell=false\nalerts=false\ntexts=true\n", "plan", "-base", e)
}

func TestPlanRunsARepositorysOwnTestsForEveryFile(t *testing.T) {
	h := newHistory(t)
	h.commit("alerts/logql.yaml", "1", "templates/app.xml", "1", "tests/shell/run.sh", "1")
	for _, f := range []string{"alerts/logql.yaml", "templates/app.xml", "README.md"} {
		base := h.git("rev-parse", "HEAD")
		h.commit(f, "of "+f)
		if out, err := h.run("plan", "-base", base); err != nil || !strings.Contains(out, "shell=true\n") {
			t.Errorf("%s: %q, %v, want shell=true", f, out, err)
		}
	}
}

func TestPlanChecksAModuleWhoseTestsReadAnother(t *testing.T) {
	h := newHistory(t)
	base := h.commit("sub/go.mod", nested, "sub/b.go", "1", "gen/go.mod", "module example.com/lib/gen\n", "gen/c.go", "1", "gen/.go-test-reads", "sub\n")
	c := h.commit("sub/b.go", "2")
	h.want("modules=[\"gen\",\"sub\"]\nsystems=[]\nweb=[]\nunused=[\"gen\",\"sub\"]\nimage=false\nshell=false\nalerts=false\ntexts=false\n", "plan", "-base", base)
	h.commit("gen/c.go", "2")
	h.want("modules=[\"gen\"]\nsystems=[]\nweb=[]\nunused=[\"gen\"]\nimage=false\nshell=false\nalerts=false\ntexts=false\n", "plan", "-base", c)
	h.commit("gen/.go-test-reads", "elsewhere\n")
	if out, err := h.run("plan"); err == nil {
		t.Errorf("a .go-test-reads that names no module gave %q, want an error", out)
	}
}

func TestPlanNamesTheOtherSystemsOfAModule(t *testing.T) {
	h := newHistory(t)
	h.commit("go.mod", root, "a.go", "1", ".go-os", "darwin,windows\n", "sub/go.mod", nested, "sub/b.go", "1")
	out, err := h.run("plan")
	if want := `systems=[{"dir":".","os":"darwin"},{"dir":".","os":"windows"}]`; err != nil || !strings.Contains(out, want) {
		t.Errorf("plan: %q, %v, want %s", out, err, want)
	}
	h.commit(".go-os", "linux\n")
	if out, err := h.run("plan"); err == nil {
		t.Errorf("a .go-os with linux gave %q, want an error", out)
	}
}

func TestNumberCountsALibraryBesideReleasesThatCarryADate(t *testing.T) {
	for _, name := range []string{"map", "example.com/map"} {
		h := newHistory(t)
		h.commit("go.mod", "module "+name+"\n", "cmd/map/main.go", "package main", "read/go.mod", "module example.com/map/read\n", "read/a.go", "package read")
		h.refused("main beside a dev", "number", "refs/heads/main")
		h.git("branch", "-m", "main")
		h.git("tag", "v2026.12.28")
		h.want(numbers(`["read/v1.0.0-dev.1"]`, ""), "number", "refs/heads/main")
		h.git("tag", "v2.0.0")
		h.refused("a version of the map", "number", "refs/tags/v2.0.0")
	}
}

func TestNumberGoesFromFirstTestVersionThroughStableToTheNextMain(t *testing.T) {
	h := newHistory(t)
	h.commit("go.mod", root, "a.go", "1")
	h.want(numbers(`["v1.0.0-dev.1"]`, ""), "number", "refs/heads/dev")
	h.git("tag", "v1.0.0-dev.1")
	h.want(numbers(`[]`, ""), "number", "refs/heads/dev")

	h.commit("a.go", "2")
	h.git("tag", "v1.0.0-dev.9")
	h.commit("a.go", "3")
	h.want(numbers(`["v1.0.0-dev.10"]`, ""), "number", "refs/heads/dev")

	h.git("tag", "v1.0.0")
	h.want(numbers(`[]`, ""), "number", "refs/heads/dev")
	h.commit("a.go", "4")
	h.want(numbers(`["v1.1.0-dev.1"]`, ""), "number", "refs/heads/dev")

	h.commit("go.mod", "module example.com/lib/v2\n")
	h.want(numbers(`["v2.0.0-dev.1"]`, ""), "number", "refs/heads/dev")
	h.git("tag", "v2.0.0-dev.1")
	h.commit("go.mod", root)
	if got, err := h.run("number", "refs/heads/dev"); err == nil {
		t.Errorf("a module path without /v2 after v2.0.0-dev.1 gave %q, want an error", got)
	}
}

func TestNumberLeavesOutWhatNobodyReceives(t *testing.T) {
	h := newHistory(t)
	h.commit("go.mod", root, "a.go", "1", "tool/go.mod", "module tool\n", "tool/x.go", "1")
	h.git("tag", "v1.0.0-dev.1")
	h.commit("a_test.go", "1", "README.md", "1", "testdata/x", "1", ".github/workflows/ci.yaml", "1", "tool/x.go", "2")
	h.want(numbers(`[]`, ""), "number", "refs/heads/dev")
}

func TestNumberNumbersARepositoryOfWorkflowsAsAWhole(t *testing.T) {
	h := newHistory(t)
	h.commit("tool/go.mod", "module tool\n", ".github/workflows/x.yaml", "1")
	h.want(numbers(`["v1.0.0-dev.1"]`, ""), "number", "refs/heads/dev")
	h.git("tag", "v1.0.0-dev.1")
	h.commit("README.md", "1")
	h.want(numbers(`[]`, ""), "number", "refs/heads/dev")
	h.commit(".github/workflows/x.yaml", "2")
	h.want(numbers(`["v1.0.0-dev.2"]`, ""), "number", "refs/heads/dev")
}

func TestNumberNumbersEachModuleByItself(t *testing.T) {
	h := newHistory(t)
	h.commit("go.mod", root, "a.go", "1", "sub/go.mod", nested, "sub/b.go", "1")
	h.git("tag", "v1.4.0")
	h.git("tag", "sub/v1.0.0-dev.3")
	h.commit("sub/b.go", "2")
	h.want(numbers(`["sub/v1.0.0-dev.4"]`, ""), "number", "refs/heads/dev")
	h.commit("a.go", "2")
	h.want(numbers(`["v1.5.0-dev.1","sub/v1.0.0-dev.4"]`, ""), "number", "refs/heads/dev")
}

func TestARepositoryThatMovedHereBeginsAgain(t *testing.T) {
	const there, here = "r\nCopyright 2026 cplieger\nhttps://github.com/before/r\n", goodNotice
	h := newHistory(t)
	h.commit("NOTICE", there, "Dockerfile", "1", "core/go.mod", nested, "core/c.go", "1", "page/package.json", `{"name": "@o/page"}`)
	h.git("tag", "v5.2.0-dev.7")
	h.git("tag", "core/v1.0.0-dev.12")
	h.git("checkout", "-q", "-b", "main")
	h.commit("README.md", "only on main")
	h.git("tag", "v5.1.5")
	h.git("checkout", "-q", "dev")
	h.commit("Dockerfile", "2")
	h.want(with(numbers(`["v5.2.0-dev.8"]`, "v5.2.0-dev.8"), "dev", "page", "@o/page", "5.2.0-dev.8"), "number", dev) // before it changes its name

	h.commit("NOTICE", here)
	first := with(numbers(`["v1.0.0-dev.1"]`, "v1.0.0-dev.1"), "dev", "page", "@o/page", "1.0.0-dev.1") // core keeps its name, and nothing in it changed
	h.want(first, "number", dev)
	h.git("tag", "v1.0.0-dev.1")
	h.want(strings.Replace(first, `["v1.0.0-dev.1"]`, "[]", 1), "number", dev)
	h.commit("Dockerfile", "3")
	h.want(with(numbers(`["v1.0.0-dev.2"]`, "v1.0.0-dev.2"), "dev", "page", "@o/page", "1.0.0-dev.2"), "number", dev)
	h.git("tag", "v1.0.0-dev.2")

	// The old stable version is neither the one before nor in the way of :latest.
	h.git("tag", "v1.0.0")
	h.want(with(stable("[]", "v1.0.0", "v1.0 v1 latest", "v1.0.0-dev.2", "v1.0.0", "", true), "latest", "page", "@o/page", "1.0.0"), "number", "refs/tags/v1.0.0")
}

func TestAModuleWithANewNameBeginsAgainByItself(t *testing.T) {
	h := newHistory(t)
	h.commit("NOTICE", goodNotice, "gen/go.mod", "module example.com/old/gen/v3\n", "gen/a.go", "1", "core/go.mod", nested, "core/c.go", "1", "rest/go.mod", "module example.com/old/rest/v2\n", "rest/r.go", "1",
		"key/go.mod", "module example.com/old/key\n", "key/k.go", "1")
	for _, name := range []string{"gen/v3.0.0", "gen/v3.1.0-dev.4", "core/v1.0.0-dev.12", "rest/v2.0.0", "key/v1.4.0-dev.4"} {
		h.git("tag", name)
	}
	h.commit("core/go.mod", "module example.com/core\n", "rest/go.mod", "module example.com/old/rest/v3\n")
	h.outOfTheWay("core/v1.0.0-dev.12")
	h.want(numbers(`["core/v1.0.0-dev.13","rest/v3.0.0-dev.1"]`, ""), "number", dev)
	h.git("tag", "core/v1.0.0-dev.13")
	h.git("tag", "rest/v3.0.0-dev.1")
	h.commit("gen/go.mod", "module example.com/gen\n", "key/go.mod", "module example.com/key\n")
	h.outOfTheWay("key/v1.4.0-dev.4")
	h.want(numbers(`["gen/v1.0.0-dev.1","key/v1.0.0-dev.1"]`, ""), "number", dev)
}

func TestEachOldVersionThatGoWouldFindIsInTheWayOfALibrary(t *testing.T) {
	h := newHistory(t)
	h.commit("go.mod", "module example.com/before\n", "a.go", "1")
	before := []string{"v0.3.3", "v0.4.0-dev.2", "v1.0.0-dev.7", "v1.6.0-dev.2"}
	for _, version := range append(before, "v2.0.0", "v3.1.0-dev.1") {
		h.git("tag", version)
	}
	h.commit("go.mod", root)
	for _, version := range before {
		h.outOfTheWay(version)
	}
	h.want(numbers(`["v1.0.0-dev.8"]`, ""), "number", dev)
}

func TestAnAppKeepsItsOldVersionsUntilItNeedsTheirNumbers(t *testing.T) {
	h := newHistory(t)
	h.commit("NOTICE", strings.Replace(goodNotice, "github.com/o/", "github.com/before/", 1), "go.mod", root, "a.go", "1", "Dockerfile", "1")
	h.git("tag", "v1.0.0")
	h.git("tag", "v1.2.0")
	h.commit("NOTICE", goodNotice)
	h.want(numbers(`["v1.0.0-dev.1"]`, "v1.0.0-dev.1"), "number", dev)
	h.git("tag", "v1.0.0-dev.1")
	err := (&repo{old: map[string]bool{"v1.0.0": true, "v1.2.0": true}, taken: parseTags([]string{"v1.0.0", "v1.2.0"})}).inTheWay(part{Image: true}, tag{name: "v1.0.0", v: [3]int{1, 0, 0}})
	if err == nil || !strings.Contains(err.Error(), "to legacy/v1.0.0 ") {
		t.Errorf("the stable version: %v", err)
	}
}

func TestAnOldNumberInTheWayIsNamed(t *testing.T) {
	h := newHistory(t)
	h.commit("go.mod", "module example.com/before\n", "a.go", "1")
	h.git("tag", "v1.0.0")
	h.git("tag", "v3.0.0")
	h.commit("go.mod", root)
	_, err := h.run("number", dev)
	if err == nil || !strings.Contains(err.Error(), "to legacy/v1.0.0") {
		t.Errorf("got %v", err)
	}
	h.git("tag", "legacy/v1.0.0", "v1.0.0")
	h.git("tag", "-d", "v1.0.0")
	h.want(numbers(`["v1.0.0-dev.1"]`, ""), "number", dev)

	h.git("tag", "v1.0.1", "v3.0.0")
	h.git("tag", "v1.0.0")
	h.commit("go.sum", "1")
	_, err = h.run("number", r10)
	if err == nil || !strings.Contains(err.Error(), "to legacy/v1.0.1") {
		t.Errorf("a patch whose number is taken: %v", err)
	}
}

func TestAModuleNobodyOutsideCanUseGetsNoNumber(t *testing.T) {
	h := newHistory(t)
	h.commit("go.mod", root, "a.go", "1", "internal/gen/go.mod", "module example.com/lib/internal/gen\n", "internal/gen/g.go", "1", "internals/go.mod", "module example.com/lib/internals\n", "internals/i.go", "1")
	h.want(numbers(`["v1.0.0-dev.1","internals/v1.0.0-dev.1"]`, ""), "number", dev)
}

func TestNumberIgnoresAPatchOfTheReleaseBranch(t *testing.T) {
	h := newHistory(t)
	h.commit("go.mod", root, "a.go", "1")
	h.git("tag", "v1.0.0")
	h.git("checkout", "-q", "-b", "release/1.0")
	h.commit("a.go", "patched")
	h.git("tag", "v1.0.1")
	h.git("checkout", "-q", "dev")
	h.commit("a.go", "2")
	h.want(numbers(`["v1.1.0-dev.1"]`, ""), "number", "refs/heads/dev")
}

func TestNumberStartsAMainVersionOfAnImage(t *testing.T) {
	h := newHistory(t)
	h.commit("go.mod", root, "a.go", "1", "Dockerfile", "1")
	h.git("tag", "v1.0.0")
	h.commit("a.go", "2")
	h.want(numbers(`["v1.1.0-dev.1"]`, "v1.1.0-dev.1"), "number", "refs/heads/dev")
	h.want(numbers(`["v2.0.0-dev.1"]`, "v2.0.0-dev.1"), "number", "-start", "2.0.0", "refs/heads/dev")
	for _, bad := range []string{"1.0.0", "2.1.0", "2.0.0-dev.1", "x"} {
		if got, err := h.run("number", "-start", bad, "refs/heads/dev"); err == nil {
			t.Errorf("-start %s gave %q, want an error", bad, got)
		}
	}
	h.git("tag", "v2.0.0-dev.1")
	h.commit("a.go", "3")
	h.want(numbers(`["v2.0.0-dev.2"]`, "v2.0.0-dev.2"), "number", "refs/heads/dev")
}

func TestParseTagRefusesOtherForms(t *testing.T) {
	for _, n := range []string{"1.0.0", "v1.0", "v01.0.0", "v1.0.0-rc.1", "v1.0.0-dev.0", "v1.0.0-dev.01", "v1.0.0-dev.", "legacy", "v1.0.0+x"} {
		if v, ok := parseTag(n); ok {
			t.Errorf("parseTag(%q) = %v, want refused", n, v)
		}
	}
}

func TestPlanChecksAGeneratorWithTheCodeItReadsAndTheFilesItWrites(t *testing.T) {
	h := newHistory(t)
	h.commit("go.mod", root, "a.go", "1", "gen/go.mod", "module example.com/lib/gen\n\nrequire example.com/go/wiregen/v3 v3.0.0\n", "gen/c.go", "1",
		"web/go.mod", "module web-ignore\n", "web/types.gen.ts", "1", "web/b.ts", "1", "README.md", "1")
	for f, want := range map[string]string{"a.go": `["gen","."]`, "web/types.gen.ts": `["gen"]`, "web/b.ts": `[]`, "README.md": `["."]`} {
		base := h.git("rev-parse", "HEAD")
		h.commit(f, "of "+f)
		if out, err := h.run("plan", "-base", base); err != nil || !strings.HasPrefix(out, "modules="+want+"\n") {
			t.Errorf("%s: %q, %v, want %s", f, out, err, want)
		}
	}
}

func TestPlanLooksAtWhatMonitorsAnApp(t *testing.T) {
	h := newHistory(t)
	h.commit("alerts/promql.yaml", "1", "docs/monitoring.md", "1", "grafana-dashboard-errors.json", "1", "testdata/grafana-dashboard.json", "1", "a.txt", "1")
	for f, want := range map[string]string{
		"alerts/promql.yaml": "true", "docs/monitoring.md": "true", "grafana-dashboard-errors.json": "true",
		"testdata/grafana-dashboard.json": "false", "a.txt": "false",
	} {
		base := h.git("rev-parse", "HEAD")
		h.commit(f, "of "+f)
		h.want("modules=[]\nsystems=[]\nweb=[]\nunused=[]\nimage=false\nshell=false\nalerts="+want+"\ntexts=true\n", "plan", "-base", base)
	}
	h.commit("rules.yaml", "1")
	for _, want := range []string{"false", "true"} { // without a test of the alerts, and with one
		base := h.git("rev-parse", "HEAD")
		h.commit("rules.yaml", "of "+want)
		h.want("modules=[]\nsystems=[]\nweb=[]\nunused=[]\nimage=false\nshell=false\nalerts="+want+"\ntexts=true\n", "plan", "-base", base)
		h.commit("alerts/promql_test.yaml", "after "+want)
	}
}
