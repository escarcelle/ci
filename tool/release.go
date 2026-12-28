package main

import (
	"bytes"
	"errors"
	"fmt"
	"io"
	"net/http"
	"os"
	"os/exec"
	"path"
	"regexp"
	"strings"
	"time"
)

const (
	registry  = "ghcr.io/"
	publisher = "escarcelle/ci/.github/workflows/publish.yaml"
)

// release checks HEAD and then makes its stable version: the branch for the
// repairs of an X.Y.0 first, the tag last, because the tag starts the
// publication and Go's public cache keeps a tag for good.
func release(r *repo, name, notes string, out io.Writer) error {
	t, ok := parseTag(name)
	if !ok || t.dev > 0 {
		return fmt.Errorf("%q is no stable version", name)
	}
	v, err := ofTag(r, t)
	if err != nil {
		return err
	}
	p, err := r.part(t.prefix)
	if err != nil {
		return err
	}
	if text, readErr := os.ReadFile(notes); readErr != nil || len(bytes.TrimSpace(text)) == 0 { //nolint:gosec // the file its caller names
		return fmt.Errorf("-notes names no text for the release page: %w", readErr)
	}
	origin, err := r.git("remote", "get-url", "origin")
	if err != nil {
		return err
	}
	repository := ownerAndName(origin[0])
	head, err := r.git("rev-parse", "HEAD")
	if err != nil {
		return err
	}
	line := "release/" + t.prefix + fmt.Sprintf("%d.%d", t.v[0], t.v[1])
	if notReady := r.ready(t, p, v.from, line, repository, head[0]); notReady != nil {
		return notReady
	}
	if t.v[2] == 0 {
		if _, err = r.git("push", "--quiet", "origin", "HEAD:refs/heads/"+line); err != nil {
			return err
		}
	}
	if _, err = r.git("tag", "--annotate", "--file", notes, "--cleanup=verbatim", name); err != nil {
		return err
	}
	if _, err = r.git("push", "--quiet", "origin", "refs/tags/"+name); err != nil {
		return err
	}
	_, err = fmt.Fprintf(out, "%s %s is made, its publication runs: https://github.com/%s/actions\n", repository, name, repository)
	return err
}

// ready holds commit to everything a stable version t of p needs.
func (r *repo) ready(t tag, p part, from, line, repository, commit string) error {
	for _, check := range []func() error{
		r.clean,
		func() error { return r.absent(t) },
		func() error { return r.onBranch(t, line) },
		func() error { return r.noTestParts(p) },
		func() error { return addressed(p.Module, repository) },
		func() error { return green(repository, commit) },
		func() error { return proven(repository, from, commit) },
	} {
		if err := check(); err != nil {
			return err
		}
	}
	return nil
}

func (r *repo) clean() error {
	files, err := r.git("status", "--porcelain")
	if err == nil && len(files) > 0 {
		return fmt.Errorf("this copy has changes that are in no commit: %s", files[0])
	}
	return err
}

func (r *repo) absent(t tag) error {
	found, err := r.git("ls-remote", "--tags", "origin", "refs/tags/"+t.String())
	if err == nil && len(found) > 0 {
		return fmt.Errorf("%s exists already", t)
	}
	return err
}

// onBranch holds a patch to the head of its branch, where the queue put it.
func (r *repo) onBranch(t tag, line string) error {
	if t.v[2] == 0 {
		return nil // its test version comes from the branch of the test versions
	}
	found, err := r.git("ls-remote", "--heads", "origin", "refs/heads/"+line)
	if err != nil {
		return err
	}
	head, err := r.git("rev-parse", "HEAD")
	if err == nil && (len(found) == 0 || !strings.HasPrefix(found[0], head[0])) {
		return fmt.Errorf("this commit is not the head of %s", line)
	}
	return err
}

var testPart = regexp.MustCompile(`(go\.escarcelle\.dev/|@escarcelle/|ghcr\.io/escarcelle/).*-dev\.`)

// noTestParts refuses a stable version that is made with a test version of ours.
func (r *repo) noTestParts(p part) error {
	for _, f := range r.files {
		if notDependency(f) || !ships(f) || !p.Image && r.owner(f).Dir != p.Dir {
			continue
		}
		b, err := os.ReadFile(path.Join(r.dir, f))
		if err != nil {
			return err
		}
		if m := testPart.Find(b); m != nil {
			return fmt.Errorf("%s names a test version of ours: %s", f, m)
		}
	}
	return nil
}

var pages = "https://"

// addressed asks the page Go asks, whether it sends the module's readers here.
func addressed(module, repository string) error {
	if module == "" || strings.HasPrefix(module, "github.com/") || !strings.Contains(module, ".") {
		return nil
	}
	c := http.Client{Timeout: 20 * time.Second}
	resp, err := c.Get(pages + module + "?go-get=1") //nolint:noctx // one request with a timeout, and the program ends
	if err != nil {
		return err
	}
	defer func() { _ = resp.Body.Close() }()
	b, err := io.ReadAll(io.LimitReader(resp.Body, 1<<20))
	if err != nil {
		return err
	}
	if want := " git https://github.com/" + repository + `"`; resp.StatusCode != http.StatusOK || !strings.Contains(string(b), want) {
		return fmt.Errorf("the page of %s does not lead to github.com/%s", module, repository)
	}
	return nil
}

func green(repository, commit string) error {
	b, err := gh("api", "-X", "GET", "repos/"+repository+"/commits/"+commit+"/check-runs", "-f", "check_name=ci / validate", "--jq", ".check_runs[].conclusion")
	if err == nil && strings.TrimSpace(b) != "success" {
		return fmt.Errorf("the checks of %s are not green: %q", commit, strings.TrimSpace(b))
	}
	return err
}

// proven asks GitHub whether our workflow built the test image from commit.
func proven(repository, version, commit string) error {
	if version == "" {
		return nil
	}
	_, err := gh("attestation", "verify", "oci://"+registry+repository+":"+version,
		"--repo", repository, "--signer-workflow", publisher, "--source-digest", commit)
	return err
}

func gh(args ...string) (string, error) {
	cmd := exec.Command("gh", args...) //nolint:gosec,noctx // always gh with our arguments, and it ends by itself
	b, err := cmd.Output()
	var exit *exec.ExitError
	if errors.As(err, &exit) {
		return "", fmt.Errorf("gh %s: %w: %s", args[0], err, bytes.TrimSpace(exit.Stderr))
	}
	return string(b), err
}

// ownerAndName reads "owner/name" from the address of a copy, https or ssh.
func ownerAndName(url string) string {
	s := strings.TrimSuffix(strings.TrimSuffix(url, "/"), ".git")
	s = strings.ReplaceAll(s, ":", "/")
	return path.Join(path.Base(path.Dir(s)), path.Base(s))
}
