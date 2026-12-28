package main

import (
	"fmt"
	"io"
	"path"
	"slices"
	"strings"
)

// versions is what one run of publish.yaml has to do.
type versions struct {
	tags     []string // to be made in git, still missing
	image    string   // number of the image, empty without one
	names    []string // names the image gets beside it
	from     string   // the test version whose image becomes the stable one; empty builds it
	stable   string   // the stable version, empty for test versions
	previous string   // the stable version before it, where the list of changes begins
	latest   bool     // stable is the highest there is
}

func (v versions) write(out io.Writer) error {
	_, err := fmt.Fprintf(out, "tags=%s\nimage=%s\nnames=%s\nfrom=%s\nstable=%s\nprevious=%s\nlatest=%t\n",
		list(v.tags), v.image, strings.Join(v.names, " "), v.from, v.stable, v.previous, v.latest)
	return err
}

// number says which versions HEAD brings when ref was pushed: a stable tag, a
// branch release/X.Y, or else the branch of the test versions.
func number(r *repo, ref, start string, rebuild bool) (versions, error) {
	if t, ok := parseTag(ref); ok {
		return ofTag(r, t)
	}
	if line, ok := strings.CutPrefix(ref, "release/"); ok {
		return patch(r, line, rebuild)
	}
	return next(r, start, rebuild)
}

// next numbers a test version of every part that changed since its last one.
func next(r *repo, start string, rebuild bool) (versions, error) {
	var v versions
	for _, p := range r.parts {
		if !p.published() {
			continue
		}
		changed, err := r.changed(p)
		if err != nil {
			return v, err
		}
		if !changed && (!rebuild || !p.Image) {
			continue
		}
		s := ""
		if p.Dir == "." {
			s = start
		}
		t, err := nextTag(r.tags, p, s)
		if err != nil {
			return v, err
		}
		v.tags = append(v.tags, t.String())
		if p.Image {
			v.image, v.names = t.String(), []string{"dev"}
		}
	}
	return v, nil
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
	if t.v[2] == 0 {
		test, testErr := r.tested(t)
		if testErr != nil {
			return v, testErr
		}
		if p.Image {
			v.from = test.String()
		}
	}
	err = v.place(r, t)
	return v, err
}

// tested is the test version of t that HEAD carries.
func (r *repo) tested(t tag) (tag, error) {
	names, err := r.git("tag", "--points-at", "HEAD")
	if err != nil {
		return tag{}, err
	}
	here := parseTags(names)
	best, ok := newest(here, t.prefix, func(d tag) bool { return d.dev > 0 && d.v == t.v })
	if !ok {
		return best, fmt.Errorf("this commit has no test version %s-dev.N", t)
	}
	return best, nil
}

// patch numbers the next version of a branch release/X.Y or release/folder/X.Y.
// By itself only an update of a part from outside is published there.
func patch(r *repo, line string, rebuild bool) (versions, error) {
	var v versions
	t, ok := parseTag(path.Join(path.Dir(line), "v"+path.Base(line)+".0"))
	if !ok {
		return v, fmt.Errorf("release/%s is not named after a version X.Y", line)
	}
	p, err := r.part(t.prefix)
	if err != nil {
		return v, err
	}
	last, ok := newest(r.tags, t.prefix, func(o tag) bool { return o.dev == 0 && o.v[0] == t.v[0] && o.v[1] == t.v[1] })
	if !ok {
		return v, nil // the branch is made a moment before its first version
	}
	files, err := r.shipped(p, last)
	if err != nil || len(files) == 0 && (!rebuild || !p.Image) || slices.ContainsFunc(files, notDependency) {
		return v, err
	}
	n := last
	n.v[2]++
	v.stable = n.String()
	v.tags = []string{v.stable}
	if p.Image {
		v.image = v.stable
	}
	err = v.place(r, n)
	return v, err
}

func notDependency(f string) bool {
	return !slices.Contains([]string{"go.mod", "go.sum", "package.json", "package-lock.json", "Dockerfile"}, path.Base(f))
}

// place fills in what stands before t, and which names t takes over: vX.Y, vX
// and latest belong to the highest version each of them can mean.
func (v *versions) place(r *repo, t tag) error {
	names, err := r.git("tag", "--list")
	if err != nil {
		return err
	}
	all := parseTags(names)
	stable := func(o tag) bool { return o.dev == 0 }
	if before, ok := newest(all, t.prefix, func(o tag) bool { return stable(o) && compare(o, t) < 0 }); ok {
		v.previous = before.String()
	}
	highest := func(level int) bool {
		top, ok := newest(all, t.prefix, func(o tag) bool { return stable(o) && slices.Equal(o.v[:level], t.v[:level]) })
		return !ok || compare(t, top) >= 0
	}
	v.latest = highest(0)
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
