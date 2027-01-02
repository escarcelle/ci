package main

import (
	"encoding/json"
	"fmt"
	"io"
	"path"
	"slices"
	"strings"
)

// trunk is the branch whose merges become test versions.
const trunk = "dev"

// versions is what one run of publish.yaml has to do.
type versions struct {
	tags     []string // to be made in git, still missing
	image    string   // number of the image, empty without one
	names    []string // names the image gets beside it
	from     string   // the test version whose image becomes the stable one; empty builds it
	stable   string   // the stable version, empty for test versions
	previous string   // the stable version before it, where the list of changes begins
	latest   bool     // stable is the highest there is
	programs string   // the version whose page offers the programs in .go-programs
	packages []sent   // what npm gets
}

func (v versions) write(out io.Writer) error {
	packages, err := json.Marshal(append([]sent{}, v.packages...))
	if err != nil {
		return err
	}
	_, err = fmt.Fprintf(out, "tags=%s\nimage=%s\nnames=%s\nfrom=%s\nstable=%s\nprevious=%s\nlatest=%t\nprograms=%s\npackages=%s\nbuild=%t\nwork=%t\n",
		list(v.tags), v.image, strings.Join(v.names, " "), v.from, v.stable, v.previous, v.latest, v.programs, packages,
		v.image != "" && v.from == "", len(v.tags) > 0 || v.image != "" || v.stable != "" || v.programs != "" || len(v.packages) > 0)
	return err
}

// number says which versions HEAD brings when ref was pushed. A version that
// HEAD carries already is named again, so a run started a second time finishes
// what the first one left.
func number(r *repo, ref, start string, rebuild bool) (versions, error) {
	onMain, err := r.worksOnMain()
	if err != nil {
		return versions{}, err
	}
	if onMain {
		// What it is as a whole gets no number here, so that nothing takes the place of its own releases.
		r.parts = slices.DeleteFunc(r.parts, func(p part) bool { return p.Dir == "." })
		if ref == "refs/heads/main" {
			return next(r, start, rebuild)
		}
	}
	if ref == "refs/heads/"+trunk {
		return next(r, start, rebuild)
	}
	if start != "" {
		return versions{}, fmt.Errorf("a new main version begins on %s, not on %s", trunk, ref)
	}
	if line, ok := strings.CutPrefix(ref, "refs/heads/release/"); ok {
		return patch(r, line, rebuild)
	}
	if t, ok := parseTag(strings.TrimPrefix(ref, "refs/tags/")); ok && strings.HasPrefix(ref, "refs/tags/") {
		return ofTag(r, t)
	}
	return versions{}, fmt.Errorf("%q is neither %s, nor release/X.Y, nor a version", ref, trunk)
}

// worksOnMain is true for a repository without a branch dev: one that publishes nothing, or
// releases of its own that are no versions, such as a map with a date.
func (r *repo) worksOnMain() (bool, error) {
	dev, err := r.git("for-each-ref", "refs/heads/"+trunk, "refs/remotes/origin/"+trunk)
	return len(dev) == 0, err
}

// next numbers a test version of every part that changed since its last one.
func next(r *repo, start string, rebuild bool) (versions, error) {
	var v versions
	for _, p := range r.parts {
		if !p.published() {
			continue
		}
		first := ""
		if p.Dir == "." {
			first = start
		}
		t, made, err := r.testVersion(p, first, rebuild)
		if err != nil {
			return v, err
		}
		if t.v == [3]int{} {
			continue
		}
		if !made {
			v.tags = append(v.tags, t.String())
		}
		if p.Image {
			v.image, v.names = t.String(), []string{trunk}
		}
		v.packages = append(v.packages, r.sends(p, t, trunk)...)
		if r.offers(p) {
			v.programs = t.String()
		}
	}
	return v, nil
}

// offers says whether the versions of p have programs to download.
func (r *repo) offers(p part) bool { return p.Dir == "." && slices.Contains(r.files, ".go-programs") }

// testVersion is the one HEAD brings of p, whether it is made already, and the
// zero tag when p did not change here.
func (r *repo) testVersion(p part, start string, rebuild bool) (t tag, made bool, err error) {
	changed, err := r.changed(p)
	if err != nil {
		return t, false, err
	}
	here, err := r.here()
	if err != nil {
		return t, false, err
	}
	t, made = newest(here, p.prefix(), func(t tag) bool { return t.dev > 0 })
	if !changed && !made {
		if changed, err = r.owed(p, rebuild); err != nil {
			return t, false, err
		}
	}
	begun := made && start == fmt.Sprintf("%d.0.0", t.v[0]) && t.v == [3]int{t.v[0], 0, 0}
	if changed || rebuild && p.Image || start != "" && !begun {
		t, err = r.nextTag(p, start)
		return t, false, err
	}
	return t, made, nil
}

// here are the versions HEAD carries.
func (r *repo) here() ([]tag, error) {
	return r.versions("--points-at", "HEAD")
}

// ofTag is the stable version somebody made by hand. X.Y.0 takes the image that
// ran as a test version; a patch has none and gets its own.
func ofTag(r *repo, t tag) (versions, error) {
	v := versions{stable: t.String()}
	if t.dev > 0 {
		return v, fmt.Errorf("%s is a test version, not a stable one", t)
	}
	p, err := r.part(t.prefix)
	if err != nil {
		return v, err
	}
	if p.Image {
		v.image = v.stable
	}
	if t.v[2] > 0 {
		on, onErr := r.git("branch", "--remotes", "--contains", "HEAD", "--list", "origin/"+line(t))
		if onErr != nil {
			return v, onErr
		}
		if len(on) == 0 {
			return v, fmt.Errorf("a patch comes from %s, where this commit is not", line(t))
		}
		err = v.place(r, p, t)
		return v, err
	}
	here, err := r.here()
	if err != nil {
		return v, err
	}
	test, ok := newest(here, t.prefix, func(d tag) bool { return d.dev > 0 && d.v == t.v })
	if !ok {
		return v, fmt.Errorf("this commit has no test version %s-dev.N", t)
	}
	if p.Image {
		v.from = test.String()
	}
	err = v.place(r, p, t)
	return v, err
}

// line is the branch that keeps the stable version t repaired.
func line(t tag) string { return fmt.Sprintf("release/%s%d.%d", t.prefix, t.v[0], t.v[1]) }

// patch numbers the next version of a branch release/X.Y or release/folder/X.Y.
// By itself only an update of a part from outside is published there, and only
// until the next stable version is out.
func patch(r *repo, name string, rebuild bool) (versions, error) {
	var v versions
	t, ok := parseTag(path.Join(path.Dir(name), "v"+path.Base(name)+".0"))
	if !ok {
		return v, fmt.Errorf("release/%s is not named after a version X.Y", name)
	}
	p, err := r.part(t.prefix)
	if err != nil {
		return v, err
	}
	n, made, err := r.nextPatch(p, t, rebuild && p.Image)
	if err != nil || n.v == [3]int{} {
		return v, err
	}
	if !made {
		v.tags = []string{n.String()}
	}
	if testErr := r.noTestParts(p); testErr != nil {
		return v, testErr
	}
	v.stable = n.String()
	if p.Image {
		v.image = v.stable
	}
	err = v.place(r, p, n)
	return v, err
}

// nextPatch is the patch HEAD brings of p on the line of t, whether it is made
// already, and the zero tag when there is none.
func (r *repo) nextPatch(p part, t tag, anew bool) (n tag, made bool, err error) {
	tags, err := r.versions()
	if err != nil {
		return n, false, err
	}
	last, ok := newest(tags, t.prefix, func(o tag) bool { return o.dev == 0 })
	if !ok || last.v[0] != t.v[0] || last.v[1] != t.v[1] {
		return n, false, nil // not out yet, or over
	}
	files, err := r.shipped(p, last)
	if err != nil || slices.ContainsFunc(files, notDependency) {
		return n, false, err // any other change waits for a tag by hand
	}
	if len(files) > 0 || anew {
		last.v[2]++
		return last, false, r.inTheWay(p, last)
	}
	here, err := r.here()
	if err != nil || last.v[2] == 0 || !slices.Contains(here, last) {
		return n, false, err // came with its own tag, or with an earlier commit
	}
	return last, true, nil
}

func notDependency(f string) bool {
	return !slices.Contains([]string{goMod, "go.sum", packageJSON, lockFile, "Dockerfile"}, path.Base(f))
}

// place fills in what stands before the version t of p, and which names t takes over:
// vX.Y, vX and latest belong to the highest version each of them can mean.
func (v *versions) place(r *repo, p part, t tag) error {
	all, err := r.versions()
	if err != nil {
		return err
	}
	stable := func(o tag) bool { return o.dev == 0 }
	if before, ok := newest(all, t.prefix, func(o tag) bool { return stable(o) && compare(o, t) < 0 }); ok {
		v.previous = before.String()
	}
	highest := func(level int) bool {
		top, ok := newest(all, t.prefix, func(o tag) bool { return stable(o) && slices.Equal(o.v[:level], t.v[:level]) })
		return !ok || compare(t, top) >= 0
	}
	v.latest = highest(0) && t.prefix == "" // GitHub shows one release as the latest
	name := "latest"
	if !highest(0) {
		name = fmt.Sprintf("release-%d.%d", t.v[0], t.v[1]) // npm refuses v1.2 as a name
	}
	v.packages = r.sends(p, t, name)
	if r.offers(p) {
		v.programs = t.String()
	}
	if v.image == "" {
		return nil
	}
	if highest(2) {
		v.names = append(v.names, fmt.Sprintf("v%d.%d", t.v[0], t.v[1]))
	}
	if highest(1) {
		v.names = append(v.names, fmt.Sprintf("v%d", t.v[0]))
	}
	if v.latest {
		v.names = append(v.names, "latest")
	}
	return nil
}

// latest says whether the version name is the highest stable one there is, whatever branch it
// came from and whatever came after it.
func latest(r *repo, name string, out io.Writer) error {
	t, ok := parseTag(name)
	if !ok {
		return fmt.Errorf("%q is no version", name)
	}
	p, err := r.part(t.prefix)
	if err != nil {
		return err
	}
	var v versions
	if t.dev == 0 {
		err = v.place(r, p, t)
	}
	if err != nil {
		return err
	}
	_, err = fmt.Fprintln(out, v.latest)
	return err
}

func (r *repo) part(prefix string) (part, error) {
	i := slices.IndexFunc(r.parts, func(p part) bool { return p.published() && p.prefix() == prefix })
	if i < 0 {
		return part{}, fmt.Errorf("nothing in %q gets versions here", "./"+prefix)
	}
	return r.parts[i], nil
}

func parseTags(names []string) []tag {
	var tags []tag
	for _, n := range names {
		if t, ok := parseTag(n); ok {
			tags = append(tags, t)
		}
	}
	return tags
}
