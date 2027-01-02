package main

import (
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

// stable is the answer for a stable version.
func stable(tags, image, names, from, version, previous string, latest bool) string {
	return fmt.Sprintf("tags=%s\nimage=%s\nnames=%s\nfrom=%s\nstable=%s\nprevious=%s\nlatest=%t\n", tags, image, names, from, version, previous, latest) +
		work(tags, image, from, version)
}

const (
	dev = "refs/heads/dev"
	r10 = "refs/heads/release/1.0"
)

func TestNumberTakesTheTestedImageForAStableVersion(t *testing.T) {
	h := newHistory(t)
	h.commit("go.mod", root, "a.go", "1", "Dockerfile", "1")
	h.git("tag", "v1.0.0-dev.1")
	h.git("tag", "v1.0.0")
	h.want(stable("[]", "v1.0.0", "v1.0 v1 latest", "v1.0.0-dev.1", "v1.0.0", "", true), "number", "refs/tags/v1.0.0")

	h.commit("a.go", "2")
	h.git("tag", "v1.1.0")
	h.refused("a commit without a test version", "number", "refs/tags/v1.1.0")
	h.git("tag", "v1.1.0-dev.1")
	h.want(stable("[]", "v1.1.0", "v1.1 v1 latest", "v1.1.0-dev.1", "v1.1.0", "v1.0.0", true), "number", "refs/tags/v1.1.0")
	h.refused("a test version as stable", "number", "refs/tags/v1.1.0-dev.1")

	// The older one, started again, takes only the names it still may have.
	h.git("checkout", "-q", "v1.0.0")
	h.want(stable("[]", "v1.0.0", "v1.0", "v1.0.0-dev.1", "v1.0.0", "", false), "number", "refs/tags/v1.0.0")
}

func (h history) refused(what string, args ...string) {
	h.t.Helper()
	if got, err := h.run(args...); err == nil {
		h.t.Errorf("%s gave %q, want an error", what, got)
	}
}

func TestLatestIsAskedOfTheVersionItself(t *testing.T) {
	h := newHistory(t)
	h.commit("go.mod", root, "a.go", "1")
	h.git("tag", "v1.2.0")
	h.git("checkout", "-q", "-b", "release/1.2")
	h.commit("go.mod", root+"\n// newer\n")
	h.git("tag", "v1.2.1")
	h.want("true\n", "latest", "v1.2.1")
	h.commit("go.mod", root+"\n// newer still\n")
	h.git("tag", "v1.2.2")
	h.git("checkout", "-q", "v1.2.1") // where its run is started again
	h.want("false\n", "latest", "v1.2.1")
	h.want("true\n", "latest", "v1.2.2")

	h.git("checkout", "-q", "dev")
	h.commit("a.go", "2")
	h.git("tag", "v1.3.0")
	h.git("branch", "-D", "release/1.2")
	h.git("checkout", "-q", "v1.2.2")
	h.want("false\n", "latest", "v1.2.2")
	h.want("false\n", "latest", "v1.4.0-dev.1")
	h.refused("a word", "latest", "newest")
	h.refused("a folder without versions", "latest", "sub/v1.0.0")
}

func TestNumberTakesNoOtherRef(t *testing.T) {
	h := newHistory(t)
	h.commit("go.mod", root, "a.go", "1")
	for _, ref := range []string{"", "dev", "v1.0.0", "refs/heads/v1.0.0", "refs/tags/dev", "refs/tags/very-new", "refs/heads/feat/x", "refs/heads/release/next", "refs/pull/1/merge"} {
		h.refused("the ref "+ref, "number", ref)
	}
	h.refused("a main version on a release branch", "number", "-start", "2.0.0", r10)
}

func TestNumberPublishesAPatchByItselfOnlyForDependencies(t *testing.T) {
	nothing := numbers("[]", "")
	h := newHistory(t)
	h.commit("go.mod", root, "a.go", "1", "Dockerfile", "1")
	h.want(nothing, "number", r10)
	h.git("tag", "v1.0.0")
	h.want(nothing, "number", r10)
	first := stable(`["v1.0.1"]`, "v1.0.1", "v1.0 v1 latest", "", "v1.0.1", "v1.0.0", true)
	h.want(first, "number", "-rebuild", r10)

	h.commit("go.mod", root+"\n// newer\n", "README.md", "2")
	h.want(first, "number", r10)
	h.git("tag", "v1.0.1")
	h.want(strings.Replace(first, `["v1.0.1"]`, "[]", 1), "number", r10)
	h.commit("README.md", "3", ".github/workflows/ci.yaml", "1")
	h.want(nothing, "number", r10)

	h.commit("go.sum", "1", "a.go", "2")
	h.want(nothing, "number", r10)
	h.want(nothing, "number", "-rebuild", r10)
	h.git("tag", "v1.0.2")
	h.refused("a patch from nowhere", "number", "refs/tags/v1.0.2")
	h.git("update-ref", "refs/remotes/origin/release/1.0", "HEAD")
	h.want(stable("[]", "v1.0.2", "v1.0 v1 latest", "", "v1.0.2", "v1.0.1", true), "number", "refs/tags/v1.0.2")

	h.commit("Dockerfile", "FROM ghcr.io/escarcelle/base:dev\n")
	h.refused("a test part of ours", "number", r10)
	h.commit("Dockerfile", "2")
	h.git("tag", "v1.1.0", "v1.0.0")
	h.want(nothing, "number", r10)
	h.git("tag", "--delete", "v1.1.0")
	h.want(stable(`["v1.0.3"]`, "v1.0.3", "v1.0 v1 latest", "", "v1.0.3", "v1.0.2", true), "number", r10)
	h.git("tag", "v2.0.0", "HEAD~1") // since then only a part from outside changed
	h.want(nothing, "number", r10)
}

func TestNumberKeepsAModuleOnItsOwnReleaseBranch(t *testing.T) {
	h := newHistory(t)
	h.commit("go.mod", root, "a.go", "1", "sub/go.mod", nested, "sub/b.go", "1")
	h.git("tag", "v1.0.0")
	h.git("tag", "sub/v1.0.0")
	h.commit("sub/go.sum", "1")
	h.want(stable(`["sub/v1.0.1"]`, "", "", "", "sub/v1.0.1", "sub/v1.0.0", false), "number", "refs/heads/release/sub/1.0")
	h.want(numbers("[]", ""), "number", r10)
}

func TestNumberFinishesAndRebuildsATestImage(t *testing.T) {
	h := newHistory(t)
	h.commit("go.mod", root, "Dockerfile", "1")
	h.git("tag", "v1.0.0-dev.1")
	h.want(numbers("[]", "v1.0.0-dev.1"), "number", dev)
	h.want(numbers(`["v1.0.0-dev.2"]`, "v1.0.0-dev.2"), "number", "-rebuild", dev)
	h.want(numbers(`["v2.0.0-dev.1"]`, "v2.0.0-dev.1"), "number", "-start", "2.0.0", dev)
	h.git("tag", "v2.0.0-dev.1")
	h.want(numbers("[]", "v2.0.0-dev.1"), "number", "-start", "2.0.0", dev)
}

// shelf is a copy with an origin beside it, a gh that answers as told, and a
// page for the module.
type shelf struct {
	history
	origin string
}

func newShelf(t *testing.T) shelf {
	t.Helper()
	s := shelf{newHistory(t), filepath.Join(t.TempDir(), "escarcelle", "trial.git")}
	s.git("init", "-q", "--bare", s.origin)
	s.git("remote", "add", "origin", s.origin)
	s.git("config", "user.name", "t")
	s.git("config", "user.email", "t@example.com")
	t.Setenv("GIT_CONFIG_GLOBAL", os.DevNull)
	bin := t.TempDir()
	stub := "#!/bin/sh\necho \"$*\" >>\"" + bin + "/calls\"\ncase \"$*\" in\n*head_sha=*) echo \"${WHOLE-8 9}\" ;;\n*runs/8/jobs*) echo failure ;;\n*runs/9/jobs*) echo \"${ALL-success}\" ;;\n*ci.yaml/runs*) echo \"${NIGHT-7 $(date -u +%FT%TZ)}\" ;;\n*runs/7/jobs*) echo \"${JOBS-success success success}\" ;;\napi*) echo \"${CHECKS-success}\" ;;\nattestation*) exit \"${PROOF-0}\" ;;\nesac\n"
	if err := os.WriteFile(filepath.Join(bin, "gh"), []byte(stub), 0o700); err != nil {
		t.Fatal(err)
	}
	t.Setenv("PATH", bin+string(os.PathListSeparator)+os.Getenv("PATH"))
	page := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		_, _ = w.Write([]byte(`<meta name="go-import" content="example.net git https://github.com/escarcelle/other">
<meta name="go-import" content="example.com git https://github.com/escarcelle/trial">`))
	}))
	t.Cleanup(page.Close)
	old := pages
	t.Cleanup(func() { pages = old })
	pages = page.URL + "/"
	return s
}

func (s shelf) release(tag string) error {
	s.t.Helper()
	notes := filepath.Join(s.t.TempDir(), "notes.md")
	if err := os.WriteFile(notes, []byte("# What changes\n\nIt greets.\n"), 0o600); err != nil {
		s.t.Fatal(err)
	}
	_, err := s.run("release", "-notes", notes, tag)
	return err
}

func (s shelf) refs() string { return s.git("ls-remote", s.origin) }

func TestReleaseMakesTheBranchAndTheTag(t *testing.T) {
	s := newShelf(t)
	c := s.commit("go.mod", root, "a.go", "1", "Dockerfile", "1")
	s.git("tag", "v1.0.0-dev.1")
	if err := s.release("v1.0.0"); err != nil {
		t.Fatal(err)
	}
	if refs := s.refs(); !strings.Contains(refs, c+"\trefs/heads/release/1.0") || !strings.Contains(refs, "refs/tags/v1.0.0") {
		t.Errorf("origin holds %q", refs)
	}
	if got := s.git("tag", "-l", "--format=%(contents)", "v1.0.0"); got != "# What changes\n\nIt greets." {
		t.Errorf("the tag says %q", got)
	}
	if err := s.release("v1.0.0"); err == nil {
		t.Error("the same version a second time was made")
	}
}

func TestReleaseEndsTheLinesBefore(t *testing.T) {
	s := newShelf(t)
	s.commit("go.mod", root, "a.go", "1")
	s.git("tag", "v1.0.0")
	s.git("push", "-q", "origin", "HEAD:refs/heads/release/1.0", "HEAD:refs/heads/release/sub/1.0", "HEAD:refs/heads/release/1.10", "HEAD:refs/heads/release/1.2", "v1.0.0")
	s.commit("a.go", "2")
	s.git("tag", "v1.3.0-dev.1")
	if err := s.release("v1.3.0"); err != nil {
		t.Fatal(err)
	}
	refs := s.refs()
	for name, want := range map[string]bool{"release/1.0": false, "release/1.2": false, "release/1.3": true, "release/1.10": true, "release/sub/1.0": true} {
		if got := strings.Contains(refs, "refs/heads/"+name); got != want {
			t.Errorf("%s is there: %t, want %t", name, got, want)
		}
	}
}

func TestReleaseLooksForTestPartsInWhatItShips(t *testing.T) {
	const part = "\nrequire go.escarcelle.dev/core v1.0.0-dev.3\n"
	files := []string{"go.mod", root, "a.go", "// tried with go.escarcelle.dev/core v1.0.0-dev.3", "testdata/go.mod", root + part, "sub/go.mod", nested + part, "sub/b.go", "1"}
	s := newShelf(t)
	s.commit(files...)
	s.git("tag", "v1.0.0-dev.1")
	if err := s.release("v1.0.0"); err != nil {
		t.Errorf("a library was held up by a part of another module: %v", err)
	}
	s = newShelf(t)
	s.commit(append(files, "Dockerfile", "1")...)
	s.git("tag", "v1.0.0-dev.1")
	if err := s.release("v1.0.0"); err == nil || !strings.HasPrefix(err.Error(), "sub/go.mod names a test version") {
		t.Errorf("an image with a module that needs a test version: %v", err)
	}
}

func TestReleaseTakesImagesThatBuildOnEachOther(t *testing.T) {
	const own = "ghcr.io/escarcelle/trial-base:dev"
	files := []string{
		"go.mod", root, "Dockerfile", "1", "images/base/Dockerfile", "FROM alpine\n", "images/build/Dockerfile", "FROM " + own + "\n",
		"docker-bake.hcl", "contexts = { \"" + own + "\" = \"target:base\", \"dev\" = \"target:base\" }\n",
	}
	s := newShelf(t)
	s.commit(files...)
	s.git("tag", "v1.0.0-dev.1")
	if err := s.release("v1.0.0"); err != nil {
		t.Errorf("an image of the same commit was taken for a test version: %v", err)
	}
	s = newShelf(t)
	s.commit(append(files, "images/build/Dockerfile", "FROM "+own+"\nCOPY --from=ghcr.io/escarcelle/other-base:dev /a /a\n")...)
	s.git("tag", "v1.0.0-dev.1")
	if err := s.release("v1.0.0"); err == nil || !strings.HasPrefix(err.Error(), "images/build/Dockerfile names a test version of ours: ghcr.io/escarcelle/other-base:dev") {
		t.Errorf("a test image of another repository: %v", err)
	}
}

func TestReleaseRefusesBeforeItMakesAnything(t *testing.T) {
	for name, spoil := range map[string]func(shelf){
		"red checks":        func(s shelf) { s.t.Setenv("CHECKS", "failure") },
		"no checks":         func(s shelf) { s.t.Setenv("CHECKS", "") },
		"an unproven image": func(s shelf) { s.t.Setenv("PROOF", "1") },
		"no run of all":     func(s shelf) { s.t.Setenv("WHOLE", "") },
		"a bad run of all":  func(s shelf) { s.t.Setenv("ALL", "failure") },
		"one that runs yet": func(s shelf) { s.t.Setenv("ALL", "null") },
		"a bad night":       func(s shelf) { s.t.Setenv("JOBS", "success success success failure") },
		"half a night":      func(s shelf) { s.t.Setenv("JOBS", "success success") },
		"no night for days": func(s shelf) {
			s.t.Setenv("NIGHT", "7 "+time.Now().Add(-49*time.Hour).UTC().Format(time.RFC3339))
		},
		"no night at all": func(s shelf) { s.t.Setenv("NIGHT", "") },
		"another repository": func(s shelf) {
			s.git("remote", "set-url", "origin", filepath.Dir(s.origin)+"/other.git")
			s.git("init", "-q", "--bare", filepath.Dir(s.origin)+"/other.git")
		},
		"a file in no commit": func(s shelf) { s.commitNothing("b.go") },
		"a test part of ours": func(s shelf) {
			s.commit("go.mod", root+"\nrequire go.escarcelle.dev/core v1.0.0-dev.3\n")
			s.git("tag", "v1.0.0-dev.2")
		},
		"a test part from before the move": func(s shelf) {
			s.commit("go.mod", root+"\nrequire github.com/cplieger/go/core v1.0.0-dev.12\n")
			s.git("tag", "v1.0.0-dev.2")
		},
		"a page for others":    func(s shelf) { s.commit("go.mod", "module example.org/lib\n"); s.git("tag", "v1.0.0-dev.2") },
		"one red check of two": func(s shelf) { s.t.Setenv("CHECKS", "success\nfailure") },
		"no test version here": func(s shelf) { s.commit("a.go", "2") },
	} {
		t.Run(name, func(t *testing.T) {
			s := newShelf(t)
			s.commit("go.mod", root, "a.go", "1", "Dockerfile", "1")
			s.git("tag", "v1.0.0-dev.1")
			spoil(s)
			err := s.release("v1.0.0")
			if err == nil {
				t.Error("it was made")
			}
			if refs := s.refs(); refs != "" {
				t.Errorf("origin holds %q after %v", refs, err)
			}
		})
	}
}

func TestReleaseNamesTheOldVersionThatHasItsNumber(t *testing.T) {
	s := newShelf(t)
	s.commit("NOTICE", strings.Replace(goodNotice, "github.com/o/", "github.com/before/", 1), "go.mod", root, "a.go", "1", "Dockerfile", "1")
	s.git("tag", "v1.0.0")
	s.commit("NOTICE", goodNotice)
	s.git("tag", "v1.0.0-dev.1")
	if err := s.release("v1.0.0"); err == nil || !strings.Contains(err.Error(), "to legacy/v1.0.0 ") {
		t.Errorf("got %v", err)
	}
	if refs := s.refs(); refs != "" {
		t.Errorf("origin holds %q", refs)
	}
}

func (h history) commitNothing(file string) {
	h.t.Helper()
	if err := os.WriteFile(filepath.Join(h.dir, file), []byte("1"), 0o600); err != nil {
		h.t.Fatal(err)
	}
}

func TestReleaseMakesAPatchOnlyFromTheHeadOfItsBranch(t *testing.T) {
	s := newShelf(t)
	s.commit("go.mod", root, "a.go", "1")
	s.git("tag", "v1.0.0")
	s.git("push", "-q", "origin", "HEAD:refs/heads/release/1.0", "v1.0.0")
	s.commit("a.go", "repaired")
	if err := s.release("v1.0.1"); err == nil {
		t.Error("a commit that is not on release/1.0 became v1.0.1")
	}
	s.git("push", "-q", "origin", "HEAD:refs/heads/release/1.0")
	s.t.Setenv("CHECKS", "success\nsuccess")
	if err := s.release("v1.0.1"); err != nil {
		t.Error(err)
	}
}

func TestOwnerAndName(t *testing.T) {
	for _, url := range []string{"https://github.com/escarcelle/ci", "https://github.com/escarcelle/ci.git", "git@github.com:escarcelle/ci.git", "ssh://git@github.com/escarcelle/ci/"} {
		if got := ownerAndName(url); got != "escarcelle/ci" {
			t.Errorf("ownerAndName(%q) = %q", url, got)
		}
	}
}

func TestNumberNamesTheVersionWhosePageOffersPrograms(t *testing.T) {
	with := func(version, answer string) string {
		return strings.NewReplacer("programs=\n", "programs="+version+"\n", "work=false", "work=true").Replace(answer)
	}
	h := newHistory(t)
	h.commit("go.mod", root, "cmd/x/main.go", "package main", ".go-programs", "./cmd/x\n", "sub/go.mod", nested, "sub/a.go", "package sub")
	h.want(with("v1.0.0-dev.1", numbers(`["v1.0.0-dev.1","sub/v1.0.0-dev.1"]`, "")), "number", dev)
	h.git("tag", "v1.0.0-dev.1")
	h.git("tag", "sub/v1.0.0-dev.1")
	h.want(with("v1.0.0-dev.1", numbers("[]", "")), "number", dev) // started again
	h.git("tag", "v1.0.0")
	h.git("tag", "sub/v1.0.0")
	h.want(with("v1.0.0", stable("[]", "", "", "", "v1.0.0", "", true)), "number", "refs/tags/v1.0.0")
	h.want(stable("[]", "", "", "", "sub/v1.0.0", "", false), "number", "refs/tags/sub/v1.0.0")

	h.commit("sub/a.go", "package sub // 2")
	h.want(numbers(`["sub/v1.1.0-dev.1"]`, ""), "number", dev)
}
