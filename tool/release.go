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
	"slices"
	"strings"
	"time"
)

const (
	registry  = "ghcr.io/"
	publisher = "escarcelle/ci/.github/workflows/publish.yaml"
	good      = "success" // how GitHub names a job that passed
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
	text, err := os.ReadFile(notes) //nolint:gosec // the file its caller names
	if err != nil {
		return err
	}
	if len(bytes.TrimSpace(text)) == 0 {
		return errors.New("the text for the release page is empty")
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
	if notReady := r.ready(t, p, v.from, repository, head[0]); notReady != nil {
		return notReady
	}
	if t.v[2] == 0 {
		if _, err = r.git("push", "--quiet", "origin", "HEAD:refs/heads/"+line(t)); err != nil {
			return err
		}
	}
	if _, err = r.git("tag", "--force", "--annotate", "--file", notes, "--cleanup=verbatim", name); err != nil {
		return err
	}
	if _, err = r.git("push", "--quiet", "origin", "refs/tags/"+name); err != nil {
		return err
	}
	if _, err = fmt.Fprintf(out, "%s %s is made, its publication runs: https://github.com/%s/actions\n", repository, name, repository); err != nil {
		return err
	}
	return r.endLines(t, out)
}

// endLines removes the branches of the lines before t: only the newest one gets
// patches, so an update there would be made and never published.
func (r *repo) endLines(t tag, out io.Writer) error {
	refs, err := r.git("ls-remote", "--heads", "origin", "refs/heads/release/"+t.prefix+"*")
	if err != nil {
		return err
	}
	for _, ref := range refs {
		commit, name, _ := strings.Cut(ref, "\trefs/heads/release/")
		old, ok := parseTag(path.Join(path.Dir(name), "v"+path.Base(name)+".0"))
		if !ok || old.prefix != t.prefix || compare(old, t) >= 0 || line(old) == line(t) {
			continue
		}
		if _, err = r.git("push", "--quiet", "origin", "--delete", "refs/heads/release/"+name); err != nil {
			return fmt.Errorf("%s is out, but its forerunner's branch release/%s is still there, remove it by hand: %w", t, name, err)
		}
		if _, err = fmt.Fprintf(out, "release/%s is over and removed, it stood at %s\n", name, commit); err != nil {
			return err
		}
	}
	return nil
}

// ready holds commit to everything a stable version t of p needs.
func (r *repo) ready(t tag, p part, from, repository, commit string) error {
	for _, check := range []func() error{
		r.clean,
		func() error { return r.inTheWay(p, t) },
		func() error { return r.absent(t) },
		func() error { return r.noTestParts(p) },
		func() error { return addressed(p.Module, repository) },
		func() error { return r.known(p, t) },
		func() error { return green(repository, commit) },
		func() error { return whole(repository, commit) },
		func() error { return proven(repository, from, commit) },
		func() error { return scanned(repository, from) },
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

var testPart = regexp.MustCompile(`(?m)^.*?((go\.escarcelle\.dev/|github\.com/cplieger/|@(escarcelle|cplieger)/|ghcr\.io/(escarcelle|cplieger)/).*(-dev\.|:dev\b))`)

// noTestParts refuses a stable version that is made with a test version of ours.
func (r *repo) noTestParts(p part) error {
	for _, f := range r.files {
		if notDependency(f) || !r.ships(f) || !p.Image && !r.holds(p, f) {
			continue
		}
		b, err := r.dependencies(f)
		if err != nil {
			return err
		}
		if m := testPart.FindSubmatch(b); m != nil {
			return fmt.Errorf("%s names a test version of ours: %s", f, m[1])
		}
	}
	return nil
}

// context is a name in docker-bake.hcl for another image of the same commit. It says ":dev",
// but no test version comes in under it.
var context = regexp.MustCompile(`"(ghcr\.io/[^"]+)"\s*=\s*"target:`)

// dependencies is what f says, without such names.
func (r *repo) dependencies(f string) ([]byte, error) {
	b, err := os.ReadFile(path.Join(r.dir, f))
	if err != nil || !strings.HasPrefix(f, "images/") {
		return b, err
	}
	bake, err := os.ReadFile(path.Join(r.dir, "docker-bake.hcl"))
	if err != nil && !errors.Is(err, os.ErrNotExist) {
		return nil, err
	}
	for _, own := range context.FindAllSubmatch(bake, -1) {
		b = bytes.ReplaceAll(b, own[1], nil)
	}
	return b, nil
}

var (
	pages    = "https://"
	goImport = regexp.MustCompile(`<meta name="go-import" content="(\S+) git https://github\.com/([^ "]+?)(\.git)?( [^"]*)?"`)
)

// addressed asks the page Go asks, whether it sends the module's readers here.
func addressed(module, repository string) error {
	if !strings.Contains(module, ".") || strings.HasPrefix(module+"/", "github.com/"+repository+"/") {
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
	for _, m := range goImport.FindAllStringSubmatch(string(b), -1) {
		if strings.HasPrefix(module+"/", m[1]+"/") && m[2] == repository && resp.StatusCode == http.StatusOK {
			return nil
		}
	}
	return fmt.Errorf("the page of %s does not lead to github.com/%s", module, repository)
}

func green(repository, commit string) error {
	b, err := gh("api", "-X", "GET", "repos/"+repository+"/commits/"+commit+"/check-runs", "-f", "check_name=ci / validate", "--jq", `.check_runs[] | select(.app.slug == "github-actions") | .conclusion`)
	if err != nil {
		return err
	}
	if all := strings.Fields(b); len(all) == 0 || slices.ContainsFunc(all, func(c string) bool { return c != good }) {
		return fmt.Errorf("the checks of %s are not green: %q", commit, all)
	}
	return nil
}

// whole asks for a good run of all checks at commit. A request leaves some of them to the
// night, and the night looks at the newest commit of the day.
func whole(repository, commit string) error {
	b, err := gh("api", "-X", "GET", "repos/"+repository+"/actions/workflows/ci.yaml/runs", "-f", "head_sha="+commit, "-f", "per_page=100", "--jq", `.workflow_runs[] | select(.event == "schedule" or .event == "workflow_dispatch") | .id`)
	if err != nil {
		return err
	}
	for id := range strings.FieldsSeq(b) {
		result, err := gh("api", "--paginate", "repos/"+repository+"/actions/runs/"+id+"/jobs?per_page=100", "--jq", `.jobs[] | select(.name == "ci / validate") | .conclusion`)
		if err != nil {
			return err
		}
		if strings.TrimSpace(result) == good {
			return nil
		}
	}
	return fmt.Errorf("no night looked at %s, and nobody started all checks for it. Do so: gh workflow run ci.yaml -R %s --ref <its test version, or release/X.Y>", commit, repository)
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

// scanned asks whether the last run of all checks on dev, at night or by hand (GitHub
// starts a timed one hours late), was good for each test image: its full
// check, and look.yaml's search for holes on both kinds of machine, which orders a new
// build when that closes a serious one and fails when the build ordered before had failed.
func scanned(repository, version string) error {
	if version == "" {
		return nil
	}
	b, err := gh("api", "-X", "GET", "repos/"+repository+"/actions/workflows/ci.yaml/runs", "-f", "branch=dev", "-f", "status=completed", "-f", "per_page=100", "--jq", `[.workflow_runs[] | select(.event == "schedule" or .event == "workflow_dispatch")][0] // empty | "\(.id) \(.created_at)"`)
	if err != nil {
		return err
	}
	id, at, _ := strings.Cut(strings.TrimSpace(b), " ")
	night, err := time.Parse(time.RFC3339, at)
	if err != nil {
		return fmt.Errorf("nobody has searched the image for holes yet, at night or by hand: %q", b)
	}
	if time.Since(night) > 48*time.Hour {
		return fmt.Errorf("the image was last searched for holes at %s. Do it again: gh workflow run ci.yaml --ref dev", at)
	}
	b, err = gh("api", "--paginate", "repos/"+repository+"/actions/runs/"+id+"/jobs?per_page=100", "--jq", `.jobs[] | select(.name == "ci / validate" or (.name | test("^look / image [(]([^,]+, )?dev, "))) | .conclusion`)
	if err != nil {
		return err
	}
	if all := strings.Fields(b); len(all) < 3 || slices.ContainsFunc(all, func(c string) bool { return c != good }) {
		return fmt.Errorf("the last run of all checks on dev, %s, was not good: %q", at, all)
	}
	return nil
}

func gh(args ...string) (string, error) {
	cmd := exec.Command("gh", args...) //nolint:noctx,gosec,nolintlint // always gh with our arguments, and it ends by itself
	b, err := cmd.Output()
	if exit, ok := errors.AsType[*exec.ExitError](err); ok {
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
