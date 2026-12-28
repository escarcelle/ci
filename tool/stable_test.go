package main

import (
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestNumberTakesTheTestedImageForAStableVersion(t *testing.T) {
	h := newHistory(t)
	h.commit("go.mod", root, "a.go", "1", "Dockerfile", "1")
	h.git("tag", "v1.0.0-dev.1")
	h.git("tag", "v1.0.0")
	h.want("tags=[]\nimage=v1.0.0\nnames=v1.0 v1 latest\nfrom=v1.0.0-dev.1\nstable=v1.0.0\nprevious=\nlatest=true\n", "number", "v1.0.0")

	h.commit("a.go", "2")
	h.git("tag", "v1.1.0")
	if got, err := h.run("number", "v1.1.0"); err == nil {
		t.Errorf("a commit without a test version gave %q, want an error", got)
	}
	h.git("tag", "v1.1.0-dev.1")
	h.want("tags=[]\nimage=v1.1.0\nnames=v1.1 v1 latest\nfrom=v1.1.0-dev.1\nstable=v1.1.0\nprevious=v1.0.0\nlatest=true\n", "number", "v1.1.0")

	if got, err := h.run("number", "v1.1.0-dev.1"); err == nil {
		t.Errorf("a test version as stable gave %q, want an error", got)
	}
}

func TestNumberPublishesAPatchByItselfOnlyForDependencies(t *testing.T) {
	const nothing = "tags=[]\nimage=\nnames=\nfrom=\nstable=\nprevious=\nlatest=false\n"
	h := newHistory(t)
	h.commit("go.mod", root, "a.go", "1", "Dockerfile", "1")
	h.git("tag", "v1.0.0")
	h.want(nothing, "number", "release/1.0")
	h.want("tags=[\"v1.0.1\"]\nimage=v1.0.1\nnames=v1.0 v1 latest\nfrom=\nstable=v1.0.1\nprevious=v1.0.0\nlatest=true\n", "number", "-rebuild", "release/1.0")

	h.commit("go.mod", root+"\n// newer\n", "README.md", "2")
	h.want("tags=[\"v1.0.1\"]\nimage=v1.0.1\nnames=v1.0 v1 latest\nfrom=\nstable=v1.0.1\nprevious=v1.0.0\nlatest=true\n", "number", "release/1.0")
	h.git("tag", "v1.0.1")
	h.want(nothing, "number", "release/1.0")

	h.commit("go.sum", "1", "a.go", "2")
	h.want(nothing, "number", "release/1.0")
	h.want(nothing, "number", "-rebuild", "release/1.0")
	h.git("tag", "v1.0.2")
	h.want("tags=[]\nimage=v1.0.2\nnames=v1.0 v1 latest\nfrom=\nstable=v1.0.2\nprevious=v1.0.1\nlatest=true\n", "number", "v1.0.2")

	h.git("checkout", "-q", "-b", "later")
	h.commit("a.go", "3")
	h.git("tag", "v1.1.0")
	h.git("checkout", "-q", "dev")
	h.commit("Dockerfile", "2")
	h.want("tags=[\"v1.0.3\"]\nimage=v1.0.3\nnames=v1.0\nfrom=\nstable=v1.0.3\nprevious=v1.0.2\nlatest=false\n", "number", "release/1.0")
	h.want(nothing, "number", "release/2.0")
	if got, err := h.run("number", "release/next"); err == nil {
		t.Errorf("release/next gave %q, want an error", got)
	}
}

func TestNumberKeepsAModuleOnItsOwnReleaseBranch(t *testing.T) {
	h := newHistory(t)
	h.commit("go.mod", root, "a.go", "1", "sub/go.mod", nested, "sub/b.go", "1")
	h.git("tag", "v1.0.0")
	h.git("tag", "sub/v1.0.0")
	h.commit("sub/go.sum", "1")
	h.want("tags=[\"sub/v1.0.1\"]\nimage=\nnames=\nfrom=\nstable=sub/v1.0.1\nprevious=sub/v1.0.0\nlatest=true\n", "number", "release/sub/1.0")
	h.want("tags=[]\nimage=\nnames=\nfrom=\nstable=\nprevious=\nlatest=false\n", "number", "release/1.0")
}

func TestNumberRebuildsATestImage(t *testing.T) {
	h := newHistory(t)
	h.commit("go.mod", root, "Dockerfile", "1")
	h.git("tag", "v1.0.0-dev.1")
	h.want(numbers(`[]`, ""), "number", "dev")
	h.want(numbers(`["v1.0.0-dev.2"]`, "v1.0.0-dev.2"), "number", "-rebuild", "dev")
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
	stub := "#!/bin/sh\necho \"$*\" >>\"" + bin + "/calls\"\ncase $1 in\napi) echo \"${CHECKS-success}\" ;;\nattestation) exit \"${PROOF-0}\" ;;\nesac\n"
	if err := os.WriteFile(filepath.Join(bin, "gh"), []byte(stub), 0o700); err != nil { //nolint:gosec // a program
		t.Fatal(err)
	}
	t.Setenv("PATH", bin+string(os.PathListSeparator)+os.Getenv("PATH"))
	page := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		_, _ = w.Write([]byte(`<meta name="go-import" content="x git https://github.com/escarcelle/trial">`))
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

func TestReleaseRefusesBeforeItMakesAnything(t *testing.T) {
	for name, spoil := range map[string]func(shelf){
		"red checks":        func(s shelf) { s.t.Setenv("CHECKS", "failure") },
		"no checks":         func(s shelf) { s.t.Setenv("CHECKS", "") },
		"an unproven image": func(s shelf) { s.t.Setenv("PROOF", "1") },
		"another repository": func(s shelf) {
			s.git("remote", "set-url", "origin", filepath.Dir(s.origin)+"/other.git")
			s.git("init", "-q", "--bare", filepath.Dir(s.origin)+"/other.git")
		},
		"a file in no commit": func(s shelf) { s.commitNothing("b.go") },
		"a test part of ours": func(s shelf) {
			s.commit("go.mod", root+"\nrequire go.escarcelle.dev/core v1.0.0-dev.3\n")
			s.git("tag", "v1.0.0-dev.2")
		},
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
