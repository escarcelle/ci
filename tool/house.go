package main

import (
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path"
	"regexp"
	"slices"
	"strings"
)

const (
	noticeFile  = "NOTICE"
	licenceFile = "LICENSE"
	packageJSON = "package.json"
)

// house names what breaks a rule that holds in every repository of ours: the form of the
// NOTICE, the licence beside each package that is published, no version in the wrong place
// of a page, and no generated file that nothing generates any more.
func house(r *repo, repository, base string, out io.Writer) error {
	var faults []string
	for _, find := range []func() ([]string, error){
		func() ([]string, error) { return r.notice(repository) }, r.copies, r.orphans,
		func() ([]string, error) { return r.pages(base) },
	} {
		found, err := find()
		if err != nil {
			return err
		}
		faults = append(faults, found...)
	}
	for _, f := range faults {
		if _, err := fmt.Fprintln(out, f); err != nil {
			return err
		}
	}
	if len(faults) > 0 {
		return fmt.Errorf("%d house rules are broken", len(faults))
	}
	return nil
}

func fault(file, format string, args ...any) string {
	return fmt.Sprintf("::error file=%s::%s", file, fmt.Sprintf(format, args...))
}

func (r *repo) notice(repository string) ([]string, error) {
	b, err := r.read(noticeFile)
	if err != nil {
		return nil, err
	}
	name := path.Base(repository)
	form := regexp.MustCompile(`^` + regexp.QuoteMeta(name) + `\nCopyright 20\d\d cplieger\nhttps://github\.com/` + regexp.QuoteMeta(repository) + `\n(\n(.+\n)+)?$`)
	if form.Match(b) {
		return nil, nil
	}
	return []string{fault(noticeFile, "It has to be three lines, %q, %q and %q, and may have one block of text after an empty line",
		name, "Copyright <year> cplieger", "https://github.com/"+repository)}, nil
}

// copies compares the licence and the notice of each package below the root with those at
// the root: who loads the package gets only its own folder.
func (r *repo) copies() ([]string, error) {
	folders, err := r.packages()
	if err != nil {
		return nil, err
	}
	var faults []string
	for _, name := range []string{licenceFile, noticeFile} {
		root, err := r.read(name)
		if err != nil {
			return nil, err
		}
		for _, dir := range folders {
			file := path.Join(dir, name)
			b, err := r.read(file)
			if err != nil {
				return nil, err
			}
			if len(b) == 0 || !bytes.Equal(b, root) {
				faults = append(faults, fault(file, "It has to be a copy of the %s at the top, because %s is published by itself", name, dir))
			}
		}
	}
	return faults, nil
}

// packages are the folders below the root that are published: Go modules, and npm
// packages with a name that are not private.
func (r *repo) packages() ([]string, error) {
	var dirs []string
	for _, p := range r.parts {
		if p.Dir != "." && p.published() {
			dirs = append(dirs, p.Dir)
		}
	}
	for _, f := range r.files {
		if path.Base(f) != packageJSON || !strings.Contains(f, "/") || sample.MatchString(f) {
			continue
		}
		b, err := r.read(f)
		if err != nil {
			return nil, err
		}
		var p struct {
			Name    string
			Private bool
		}
		if err := json.Unmarshal(b, &p); err != nil {
			return nil, fmt.Errorf("%s: %w", f, err)
		}
		if p.Name != "" && !p.Private {
			dirs = append(dirs, path.Dir(f))
		}
	}
	slices.Sort(dirs)
	return slices.Compact(dirs), nil
}

var (
	generator = regexp.MustCompile(`\w\.\w+/(\S*/)?wiregen(/v\d+)?([^/\w]|$)`) // in a comment too, for one that reaches it through another package
	program   = regexp.MustCompile(`(?m)^package main\b`)
	tagged    = regexp.MustCompile(`(?m)^//go:build `)
	made      = regexp.MustCompile(`\.gen\.[^/]+$|(^|/)wiregen-manifest\.json$`)
	served    = regexp.MustCompile(`(^|/)(static|dist)/`)
)

// orphans looks for wiregen's files in a repository with Go code, none of whose programs
// makes them. One behind a build tag does not count, because nothing here runs it.
func (r *repo) orphans() ([]string, error) {
	i := slices.IndexFunc(r.files, func(f string) bool {
		return made.MatchString(f) && !sample.MatchString(f) && !served.MatchString(f)
	})
	if i < 0 || !slices.ContainsFunc(r.parts, func(p part) bool { return p.Code }) {
		return nil, nil
	}
	for _, f := range r.files {
		if !strings.HasSuffix(f, ".go") || strings.HasSuffix(f, "_test.go") || sample.MatchString(f) {
			continue
		}
		b, err := r.read(f)
		if err != nil || generator.Match(b) && program.Match(b) && !tagged.Match(b) {
			return nil, err
		}
	}
	return []string{fault(r.files[i], "It is a generated file, and no program here is built with wiregen, so nothing keeps it up to date")}, nil
}

// read is what a file holds, nothing without one.
func (r *repo) read(file string) ([]byte, error) {
	b, err := os.ReadFile(path.Join(r.dir, file))
	if errors.Is(err, os.ErrNotExist) {
		return nil, nil
	}
	return b, err
}
