package main

import (
	"bytes"
	"crypto/sha256"
	"errors"
	"fmt"
	"go/ast"
	"go/parser"
	"go/token"
	"io"
	"os"
	"path"
	"regexp"
	"slices"
	"strconv"
	"strings"
)

const (
	noticeFile  = "NOTICE"
	licenceFile = "LICENSE"
	packageJSON = "package.json"
	lockFile    = "package-lock.json"
)

// house names what breaks a rule that holds in every repository of ours: the form of the
// NOTICE, the licence beside each package that is published, the address npm finds its
// source by, no version in the wrong place of a page, no generated file that nothing generates any more,
// no line in a library's go.mod that holds for us alone, and no way around what envx takes for a name.
func house(r *repo, repository, base string, out io.Writer) error {
	var faults []string
	for _, find := range []func() ([]string, error){
		func() ([]string, error) { return r.notice(repository) }, r.copies, r.orphans, r.private, r.keys,
		func() ([]string, error) { return r.origins(repository), nil },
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

// licences are the SHA-256 of the texts an npm package may have in place of the one at the
// top, each run of white space as one space.
var licences = map[string]string{
	"Apache-2.0": "0ffddef9e48f8a09aed5caf2d44f7ba1c1be2d9b8e0a6f693b1635b2d5566645",
	"MPL-2.0":    "e8ba82e63ba908724aaee6043943c5a2629b9ebf1af581ea0eea19a713123685",
}

// licensed reports whether text is the licence of the package in dir: the whole text of the
// one its package.json names, when root is another, as for a font among programs, and
// otherwise a copy of root.
func (r *repo) licensed(dir string, text, root []byte) bool {
	sum := func(b []byte) string {
		return fmt.Sprintf("%x", sha256.Sum256(bytes.Join(bytes.Fields(b), []byte(" "))))
	}
	name, _ := r.npm[dir].License.(string)
	if want, ok := licences[name]; ok && sum(root) != want {
		return sum(text) == want
	}
	return bytes.Equal(text, root)
}

// copies compares the licence and the notice of each package below the root with those at
// the root: who loads the package gets only its own folder.
func (r *repo) copies() ([]string, error) {
	folders := r.packages()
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
			if len(b) == 0 || name == noticeFile && !bytes.Equal(b, root) || name == licenceFile && !r.licensed(dir, b, root) {
				faults = append(faults, fault(file, "It has to be a copy of the %s at the top, or the whole text of another licence that its package.json names, because %s is published by itself", name, dir))
			}
		}
	}
	return faults, nil
}

// packages are the folders below the root that are published: Go modules and npm packages.
func (r *repo) packages() []string {
	dirs := r.npmFolders()
	for _, p := range r.parts {
		if p.published() {
			dirs = append(dirs, p.Dir)
		}
	}
	slices.Sort(dirs)
	return slices.DeleteFunc(slices.Compact(dirs), func(dir string) bool { return dir == "." })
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

var private = regexp.MustCompile(`(?m)^[ \t]*(replace|exclude)[ \t(]`)

// private looks for lines in the go.mod of a library that Go obeys only here. Who loads
// the library gets other code than its tests ran with.
func (r *repo) private() ([]string, error) {
	var faults []string
	for _, p := range r.parts {
		if !p.library() || p.Image {
			continue
		}
		file := path.Join(p.Dir, "go.mod")
		b, err := r.read(file)
		if err != nil {
			return nil, err
		}
		for _, m := range private.FindAllString(string(b), -1) {
			faults = append(faults, fault(file, "Go obeys %q only here. Who loads this library would get other code than was tested", m))
		}
	}
	return faults, nil
}

var (
	envx   = regexp.MustCompile(`/envx(/v\d+)?$`)
	makers = []string{"K", "KeyOf"}
)

// keys looks for envx.K and envx.KeyOf other than in a call. Go lets a call give them only a
// constant, so that no error and no log line can hold a value in place of a variable's name.
// Handed on as a value they would take any text.
func (r *repo) keys() ([]string, error) {
	var faults []string
	for _, f := range r.files {
		if !strings.HasSuffix(f, ".go") || sample.MatchString(f) {
			continue
		}
		b, err := r.read(f)
		if err != nil {
			return nil, err
		}
		set := token.NewFileSet()
		tree, err := parser.ParseFile(set, f, b, parser.SkipObjectResolution)
		if err != nil {
			return nil, err
		}
		for _, n := range handedOn(tree) {
			faults = append(faults, fault(fmt.Sprintf("%s,line=%d", f, set.Position(n.Pos()).Line),
				"Call envx.K and envx.KeyOf directly, and give the import no dot. Handed on as a value they take any text, and a log line could hold the value of a variable in place of its name"))
		}
	}
	return faults, nil
}

// handedOn are the places where a file names envx.K or envx.KeyOf without calling it, and an
// import of envx with a dot, which hides them.
func handedOn(tree *ast.File) []ast.Node {
	var found []ast.Node
	names := map[string]bool{}
	for _, i := range tree.Imports {
		name, _ := strconv.Unquote(i.Path.Value) // the parser has refused what cannot be unquoted
		switch {
		case !envx.MatchString(name):
		case i.Name == nil:
			names["envx"] = true
		case i.Name.Name == ".":
			found = append(found, i)
		default:
			names[i.Name.Name] = true
		}
	}
	called := map[ast.Expr]bool{}
	ast.Inspect(tree, func(n ast.Node) bool {
		switch n := n.(type) {
		case *ast.CallExpr:
			called[ast.Unparen(n.Fun)] = true
		case *ast.SelectorExpr:
			if x, ok := n.X.(*ast.Ident); ok && names[x.Name] && slices.Contains(makers, n.Sel.Name) && !called[n] {
				found = append(found, n)
			}
		}
		return true
	})
	return found
}

// read is what a file holds, nothing without one.
func (r *repo) read(file string) ([]byte, error) {
	b, err := os.ReadFile(path.Join(r.dir, file))
	if errors.Is(err, os.ErrNotExist) {
		return nil, nil
	}
	return b, err
}
