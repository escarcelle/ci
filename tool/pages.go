package main

import (
	"fmt"
	"path"
	"regexp"
	"slices"
	"strconv"
	"strings"
)

const numbered = `v?\d+\.\d+\.\d+(-[\w.-]+)?`

var (
	sample    = regexp.MustCompile(`(^|/)(testdata|fixtures|node_modules)/`)
	page      = regexp.MustCompile(`(^|/)docs/.*\.md$`)
	fence     = regexp.MustCompile("^ {0,3}(`{3,}|~{3,})[ \t]*(.*)$")
	upgrading = regexp.MustCompile(`(?i)^ {0,3}#{1,6}[ \t]+(upgrading[ \t]+to|from|since)[ \t](.*[^\w.])?` + numbered + `([^\w.]|\.?$|\.[^\d])`)
	bare      = regexp.MustCompile("^ {0,3}#{1,6}[ \t]+`?" + numbered + "`?([ \t]*(to|\\.\\.\\.?)[ \t]*`?" + numbered + "`?)?[ \t#]*$")
	between   = regexp.MustCompile("git[ \t]+diff(?:[ \t]+-[^\\s`]*)*[ \t]+((?:<[^>\n]*>|[^\\s`<])+)")
	dots      = regexp.MustCompile(`\.\.\.?`)
	tagName   = regexp.MustCompile(`^([\w.-]+/)*` + numbered + `$`)
)

// pages looks for versions where a reader is led astray by them: in the title of a section,
// which should name the change, and where one is named that is not out. It reads what a
// request adds, because old pages have titles from before this rule.
func (r *repo) pages(base string) ([]string, error) {
	if base == "" {
		return nil, nil
	}
	added, err := r.added(base)
	if err != nil {
		return nil, err
	}
	names, err := r.git("tag")
	if err != nil {
		return nil, err
	}
	var faults []string
	for _, f := range r.files {
		if lines, changed := added[f]; changed && page.MatchString(f) && !sample.MatchString(f) {
			found, err := r.page(f, names, lines)
			if err != nil {
				return nil, err
			}
			faults = append(faults, found...)
		}
	}
	return faults, nil
}

func (r *repo) page(file string, tags []string, lines map[int]bool) ([]string, error) {
	var faults []string
	if lines[0] && ahead(parseTags(tags), file) {
		faults = append(faults, fault(file, "It is named for a version that is not out yet"))
	}
	b, err := r.read(file)
	for _, l := range flaws(tags, file, string(b)) {
		if lines[l.number] {
			faults = append(faults, fault(fmt.Sprintf("%s,line=%d", file, l.number), "%s", l.fault))
		}
	}
	return faults, err
}

func flaws(tags []string, file, text string) []flaw {
	moving := path.Base(file) == "migrating.md"
	found := titled(text, moving)
	if moving {
		found = append(found, unknown(tags, text)...)
	}
	return found
}

// flaw is a fault of a page and the line it stands on, counted from 1.
type flaw struct {
	number int
	fault  string
}

var hunk = regexp.MustCompile(`^@@ -\S+ \+(\d+)(?:,(\d+))? @@`)

// added are the lines of each file that were not there at base; 0 stands for a file that is
// new or has a new name.
func (r *repo) added(base string) (map[string]map[int]bool, error) {
	fresh, err := r.git("diff", "--name-only", "--find-renames", "--diff-filter=AR", base+"...HEAD")
	if err != nil {
		return nil, err
	}
	diff, err := r.git("diff", "--unified=0", "--find-renames", "--no-color", "--no-ext-diff", base+"...HEAD")
	if err != nil {
		return nil, err
	}
	lines := map[string]map[int]bool{"": {}} // git writes a name with a quote or a tab in it otherwise, so it has none here
	for _, f := range fresh {
		lines[f] = map[int]bool{0: true}
	}
	file := ""
	for _, l := range diff {
		if strings.HasPrefix(l, "diff --git ") {
			file = ""
			continue
		}
		if name, ok := strings.CutPrefix(l, "+++ b/"); ok {
			file = strings.TrimSuffix(name, "\t")
			if lines[file] == nil {
				lines[file] = map[int]bool{}
			}
			continue
		}
		first, count := span(l)
		for n := range count {
			lines[file][first+n] = true
		}
	}
	return lines, nil
}

// span is where a hunk stands in the new file: "@@ -3 +4,2 @@" begins at line 4 and has two.
func span(l string) (first, count int) {
	m := hunk.FindStringSubmatch(l)
	if m == nil {
		return 0, 0
	}
	first, _ = strconv.Atoi(m[1])
	if m[2] == "" {
		return first, 1
	}
	count, _ = strconv.Atoi(m[2])
	return first, count
}

// ahead reports whether a page is named for a version above every tag of its part: the
// folder around docs/ when that has tags of its own, else the root.
func ahead(tags []tag, file string) bool {
	part := file[:strings.LastIndex("/"+file, "/docs/")]
	if _, ok := newest(tags, part, nil); !ok {
		part = ""
	}
	t, ok := parseTag(part + "v" + strings.TrimPrefix(strings.TrimSuffix(path.Base(file), ".md"), "v"))
	best, found := newest(tags, part, nil)
	return ok && (!found || compare(t, best) > 0)
}

// titled finds the lines that title a section by a version. On the page about moving to a
// newer one a title that is only a version counts too.
func titled(text string, moving bool) []flaw {
	var found []flaw
	open, number := "", 0
	for l := range strings.Lines(text) {
		number++
		l = strings.TrimRight(l, "\r\n")
		open = block(open, l)
		if open == "" && (upgrading.MatchString(l) || moving && bare.MatchString(l)) {
			found = append(found, flaw{number, "Name the section by what changes, not by a version"})
		}
	}
	return found
}

// block is the fence of the block of code that goes on after a line, given the one before
// it, and empty outside of one. Only a fence as long, with nothing behind it, ends a block.
func block(open, l string) string {
	m := fence.FindStringSubmatch(l)
	switch {
	case m == nil:
		return open
	case open == "" && (m[1][0] == '~' || !strings.Contains(m[2], "`")): // else it is code within a line
		return m[1]
	case open != "" && strings.HasPrefix(m[1], open) && m[2] == "":
		return ""
	}
	return open
}

// unknown finds each end of a `git diff <old>..<new>` that is a version without a tag.
func unknown(tags []string, text string) []flaw {
	var found []flaw
	number := 0
	for l := range strings.Lines(text) {
		number++
		for _, m := range between.FindAllStringSubmatch(l, -1) {
			ends := dots.Split(m[1], -1)
			if len(ends) != 2 {
				continue
			}
			for _, end := range ends {
				end = strings.TrimPrefix(strings.TrimPrefix(strings.Trim(end, `*_'".,;:!?()[]`), "refs/"), "tags/")
				if tagName.MatchString(end) && !slices.Contains(tags, end) {
					found = append(found, flaw{number, end + " is not the name of a tag"})
				}
			}
		}
	}
	return found
}
