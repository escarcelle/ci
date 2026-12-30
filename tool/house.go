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
// NOTICE, the licence beside each package that is published, no page with a version for a
// title, because such a page is about a day and not about a change, and no generated file
// that nothing generates any more.
func house(r *repo, repository string, out io.Writer) error {
	var faults []string
	for _, find := range []func() ([]string, error){
		func() ([]string, error) { return r.notice(repository) }, r.copies, r.titles, r.orphans,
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

const numbered = `v?\d+\.\d+\.\d+(-[\w.-]+)?`

var (
	sample    = regexp.MustCompile(`(^|/)(testdata|fixtures|node_modules)/`)
	page      = regexp.MustCompile(`(^|/)docs/.*\.md$`)
	fence     = regexp.MustCompile("^ {0,3}(```|~~~)")
	upgrading = regexp.MustCompile(`(?i)^ {0,3}#{1,6}[ \t]+(upgrading[ \t]+to|from|since)[ \t](.*[^\w.])?` + numbered + `([^\w.]|\.?$|\.[^\d])`)
	bare      = regexp.MustCompile("^ {0,3}#{1,6}[ \t]+`?" + numbered + "`?([ \t]*(to|\\.\\.\\.?)[ \t]*`?" + numbered + "`?)?[ \t#]*$")
)

func (r *repo) titles() ([]string, error) {
	var faults []string
	for _, f := range r.files {
		if !page.MatchString(f) || sample.MatchString(f) {
			continue
		}
		b, err := r.read(f)
		if err != nil {
			return nil, err
		}
		for _, n := range versioned(string(b), path.Base(f) == "migrating.md") {
			faults = append(faults, fault(fmt.Sprintf("%s,line=%d", f, n), "Name the section by what changes, not by a version"))
		}
	}
	return faults, nil
}

// versioned are the numbers of the lines that title a section by a version. On the page
// about moving to a newer one a title that is only a version counts too.
func versioned(text string, moving bool) []int {
	var lines []int
	example, number := false, 0
	for line := range strings.Lines(text) {
		number++
		line = strings.TrimRight(line, "\r\n")
		if fence.MatchString(line) {
			example = !example
		}
		if !example && (upgrading.MatchString(line) || moving && bare.MatchString(line)) {
			lines = append(lines, number)
		}
	}
	return lines
}

var (
	generator = regexp.MustCompile(`/wiregen(/v\d+)? v\d`)
	made      = regexp.MustCompile(`\.gen\.[^/]+$|(^|/)wiregen-manifest\.json$`)
)

// orphans looks for wiregen's files in a repository with Go modules, none of which uses it.
func (r *repo) orphans() ([]string, error) {
	modules := false
	for _, p := range r.parts {
		if !p.Code {
			continue
		}
		b, err := r.read(path.Join(p.Dir, goMod))
		if err != nil || generator.Match(b) {
			return nil, err
		}
		modules = true
	}
	i := slices.IndexFunc(r.files, func(f string) bool { return made.MatchString(f) && !sample.MatchString(f) })
	if !modules || i < 0 {
		return nil, nil
	}
	return []string{fault(r.files[i], "It is a generated file, and no module here uses wiregen, so nothing keeps it up to date")}, nil
}

// read is what a file holds, nothing without one.
func (r *repo) read(file string) ([]byte, error) {
	b, err := os.ReadFile(path.Join(r.dir, file))
	if errors.Is(err, os.ErrNotExist) {
		return nil, nil
	}
	return b, err
}
