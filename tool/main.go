// Command citool answers what the workflows ask about a repository: which parts
// did a change touch (plan), what is due tonight (days), does it keep our own rules
// (house), which versions does this commit bring (number), and is a version the
// highest one (latest).
// With release an agent checks a commit and makes its stable version.
package main

import (
	"cmp"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path"
	"regexp"
	"slices"
	"strconv"
	"strings"
)

func main() {
	if err := run(os.Args[1:], os.Stdout); err != nil {
		fmt.Fprintln(os.Stderr, "citool:", err)
		os.Exit(1)
	}
}

func run(args []string, out io.Writer) error {
	if len(args) == 0 {
		return errors.New("usage: citool plan [-base commit] | days [-run id] <owner/name> | house [-base commit] <owner/name> | number [-start X.0.0] [-rebuild] <full ref> | latest <tag> | release -notes file <tag>")
	}
	fs := flag.NewFlagSet(args[0], flag.ContinueOnError)
	base := fs.String("base", "", "commit the change starts from; empty checks everything")
	start := fs.String("start", "", "first number of a new main version, X.0.0, for the root part")
	rebuild := fs.Bool("rebuild", false, "number the image although nothing changed")
	night := fs.Int64("run", 0, "number of the timed run that asks; 0 for one started by hand")
	notes := fs.String("notes", "", "file with the text of the release page")
	if err := fs.Parse(args[1:]); err != nil {
		return err
	}
	r, err := load(".")
	if err != nil {
		return err
	}
	switch args[0] {
	case "plan":
		return plan(r, *base, out)
	case "days":
		return days(r, fs.Arg(0), *night, out)
	case "house":
		return house(r, fs.Arg(0), *base, out)
	case "number":
		v, err := number(r, fs.Arg(0), *start, *rebuild)
		if err != nil {
			return err
		}
		return v.write(out)
	case "latest":
		return latest(r, fs.Arg(0), out)
	case "release":
		return release(r, fs.Arg(0), *notes, out)
	}
	return fmt.Errorf("unknown command %q", args[0])
}

const goMod = "go.mod"

// repo is what the working tree and its tags hold.
type repo struct {
	dir     string
	files   []string
	parts   []part
	npm     map[string]npmPackage // by folder
	tags    []tag                 // the versions that count
	taken   []tag                 // every number there is
	old     map[string]bool
	carried []string // every pattern of a //go:embed
}

// part is a directory that gets versions of its own: a Go module, the root with
// its image, an npm package, or a whole repository that has none of them at the top,
// as ci itself.
type part struct {
	Dir     string
	Module  string // empty without a go.mod
	Code    bool   // false for a go.mod that only keeps a folder out of the module around it
	Image   bool
	Package bool
	Whole   bool
}

// published is false for a tool of the repository.
func (p part) published() bool { return p.Image || p.Whole || p.Package || p.library() }

// library is a Go module others can ask for. That of a tool has a path without a dot, and
// one below a folder internal can be used by nobody outside.
func (p part) library() bool {
	return p.Code && strings.Contains(p.Module, ".") && !strings.Contains(p.Module+"/", "/internal/")
}

func (p part) prefix() string {
	if p.Dir == "." {
		return ""
	}
	return p.Dir + "/"
}

func load(dir string) (*repo, error) {
	r := &repo{dir: dir}
	files, err := r.git("ls-files")
	if err != nil {
		return nil, err
	}
	r.files = files
	image := slices.Contains(files, "Dockerfile")
	for _, f := range files {
		if path.Base(f) != goMod || strings.Contains("/"+f, "/testdata/") {
			continue
		}
		b, readErr := os.ReadFile(path.Join(dir, f))
		if readErr != nil {
			return nil, readErr
		}
		m := modulePath(string(b))
		if m == "" {
			return nil, fmt.Errorf("%s names no module", f)
		}
		r.parts = append(r.parts, part{Dir: path.Dir(f), Module: m})
	}
	for i, p := range r.parts {
		r.parts[i].Code = slices.ContainsFunc(files, func(f string) bool {
			return strings.HasSuffix(f, ".go") && !strings.Contains("/"+f, "/testdata/") && r.owner(f) == p
		})
	}
	if i := slices.IndexFunc(r.parts, func(p part) bool { return p.Dir == "." }); i >= 0 {
		r.parts[i].Image = image
	} else if image {
		r.parts = append(r.parts, part{Dir: ".", Image: true})
	}
	if packErr := r.loadPackages(); packErr != nil {
		return nil, packErr
	}
	if nameErr := r.renamed(); nameErr != nil {
		return nil, nameErr
	}
	r.tags, err = r.versions("--merged", "HEAD")
	return r, err
}

// versions are the tags that name a version and count, those in HEAD's history alone with
// "--merged", "HEAD".
func (r *repo) versions(where ...string) ([]tag, error) {
	names, err := r.git(append([]string{"tag"}, where...)...)
	return slices.DeleteFunc(parseTags(names), func(t tag) bool { return r.old[t.name] }), err
}

var major = regexp.MustCompile(`/v\d+$`)

// renamed finds the versions that a part had under another name. A Go module has the name
// its go.mod gives it, everything else that of the repository, whose address is in the
// NOTICE. So the count begins again with the commit that brings the new name.
func (r *repo) renamed() error {
	names, err := r.git("tag")
	if err != nil {
		return err
	}
	r.taken, r.old = parseTags(names), map[string]bool{}
	notice, err := r.read(noticeFile)
	if err != nil {
		return err
	}
	address := regexp.MustCompile(`(?m)^https://github\.com/\S+$`).FindString(string(notice))
	for _, p := range r.parts {
		file, line := noticeFile, regexp.QuoteMeta(address)
		if p.library() && !p.Image {
			file, line = path.Join(p.Dir, goMod), `module "?`+regexp.QuoteMeta(major.ReplaceAllString(p.Module, ""))+`(/v[0-9]+)?"?`
		} else if address == "" {
			continue
		}
		if err := r.keep(p, file, line); err != nil {
			return err
		}
	}
	return nil
}

// keep marks each version of p as old in which no line of file is this one.
func (r *repo) keep(p part, file, line string) error {
	var names []string
	for _, t := range r.taken {
		if t.prefix == p.prefix() {
			names = append(names, t.name)
		}
	}
	if len(names) == 0 {
		return nil
	}
	same, err := r.git(slices.Concat([]string{"grep", "--files-with-matches", "--extended-regexp", "-e", "^" + line + "$"}, names, []string{"--", file})...)
	var exit *exec.ExitError
	if errors.As(err, &exit) && exit.ExitCode() == 1 {
		err = nil // in none of them
	}
	for _, name := range names {
		r.old[name] = !slices.Contains(same, name+":"+file)
	}
	return err
}

func modulePath(gomod string) string {
	for line := range strings.Lines(gomod) {
		if f := strings.Fields(line); len(f) >= 2 && f[0] == "module" {
			return strings.Trim(f[1], `"`)
		}
	}
	return ""
}

func (r *repo) git(args ...string) ([]string, error) {
	cmd := exec.Command("git", append([]string{"-c", "core.quotePath=false"}, args...)...) //nolint:gosec,noctx // always git with our arguments, and it ends by itself
	cmd.Dir = r.dir
	cmd.Stderr = os.Stderr
	b, err := cmd.Output()
	if err != nil {
		return nil, fmt.Errorf("git %s: %w", strings.Join(args, " "), err)
	}
	return strings.FieldsFunc(string(b), func(c rune) bool { return c == '\n' }), nil
}

// owner is the deepest part whose directory holds f, or the zero part.
func (r *repo) owner(f string) part {
	var best part
	for _, p := range r.parts {
		if strings.HasPrefix(f, p.prefix()) && (best.Dir == "" || len(p.prefix()) > len(best.prefix())) {
			best = p
		}
	}
	return best
}

// since are the files that changed since base, and whether everything is to be
// checked: without a base, and when a workflow changed.
func (r *repo) since(base string) (changed []string, all bool, err error) {
	if base == "" {
		return r.files, true, nil
	}
	changed, err = r.git("diff", "--name-only", "--no-renames", base+"...HEAD")
	return changed, slices.ContainsFunc(changed, func(f string) bool { return strings.HasPrefix(f, ".github/workflows/") }), err
}

// monitoring is a file with alerts, the page that lists them, or a dashboard.
var monitoring = regexp.MustCompile(`^(alerts/|docs/monitoring\.md$|grafana-dashboard[^/]*\.json$)`)

// monitors reports whether f counts for the alerts. A test of them may read a rule file
// that lies anywhere.
func (r *repo) monitors(f string) bool {
	return monitoring.MatchString(f) || path.Ext(f) == ".yaml" && slices.Contains(r.files, "alerts/promql_test.yaml")
}

var script = regexp.MustCompile(`\.sh$|^tests/image-smoke\.conf$`)

// scripts reports whether f counts for the shell scripts. Tests of a repository's own may
// read any file: the alerts, the templates of a store, a Dockerfile.
func (r *repo) scripts(f string) bool {
	return script.MatchString(f) || slices.Contains(r.files, "tests/shell/run.sh")
}

// plan writes the parts a pull request has to check.
func plan(r *repo, base string, out io.Writer) error {
	changed, all, err := r.since(base)
	if err != nil {
		return err
	}
	var modules []string
	image := false
	for _, p := range r.parts {
		touched, touchErr := r.touched(p, changed)
		if touchErr != nil {
			return touchErr
		}
		if p.Code && (all || touched) {
			modules = append(modules, p.Dir)
		}
		// A build may copy any file of the repository, other modules included.
		image = image || p.Image && (all || slices.ContainsFunc(changed, r.ships))
	}
	anyOf := func(is func(string) bool) bool {
		return slices.ContainsFunc(changed, is) || all && slices.ContainsFunc(r.files, is)
	}
	shell := anyOf(r.scripts)
	alerts := anyOf(r.monitors)
	// Any file may be the one a text links to.
	texts := slices.ContainsFunc(r.files, func(f string) bool { return strings.HasSuffix(f, ".md") })
	web, err := r.web(changed, all)
	if err != nil {
		return err
	}
	systems, err := r.systems(modules)
	if err != nil {
		return err
	}
	_, err = fmt.Fprintf(out, "modules=%s\nsystems=%s\nweb=%s\nunused=%s\nimage=%t\nshell=%t\nalerts=%t\ntexts=%t\n", list(modules), systems, web, list(withTop(modules, web)), image, shell, alerts, texts)
	return err
}

// withTop are the folders where unused code is looked for. The top reads the web packages
// below it as well.
func withTop(modules []string, web string) []string {
	if web == "[]" || slices.Contains(modules, ".") {
		return modules
	}
	return append([]string{"."}, modules...)
}

var (
	wiregen   = regexp.MustCompile(`/wiregen(/v\d+)? v\d`)
	generated = regexp.MustCompile(`\.go$|\.gen\.|(^|/)wiregen-manifest\.json$`)
)

// touched reports whether a change has to check p: one to a file of its own, to a module
// its tests read, or to a go.mod below it, which changes what p holds as it comes or goes.
// A module with a generator reads Go code anywhere, and writes files anywhere.
func (r *repo) touched(p part, changed []string) (bool, error) {
	reads, err := r.line(p.Dir, ".go-test-reads", r.modules())
	if err != nil || !p.Code {
		return slices.ContainsFunc(changed, func(f string) bool { return r.owner(f).Dir == p.Dir }), err
	}
	mod, err := os.ReadFile(path.Join(r.dir, p.Dir, goMod))
	generates := wiregen.Match(mod)
	return slices.ContainsFunc(changed, func(f string) bool {
		owner := r.owner(f).Dir
		return owner == p.Dir || slices.Contains(reads, owner) || path.Base(f) == goMod && strings.HasPrefix(f, p.prefix()) || generates && generated.MatchString(f)
	}), err
}

// system is a module and a system beside Linux that it is made for.
type system struct {
	Dir string `json:"dir"`
	OS  string `json:"os"`
}

// systems reads them from a file .go-os beside the go.mod.
func (r *repo) systems(modules []string) (string, error) {
	systems := []system{}
	for _, dir := range modules {
		names, err := r.line(dir, ".go-os", []string{"darwin", "windows"})
		if err != nil {
			return "", err
		}
		for _, name := range names {
			systems = append(systems, system{Dir: dir, OS: name})
		}
	}
	b, err := json.Marshal(systems)
	return string(b), err
}

// line reads a file with one line of names, such as "darwin,windows". Without the file it is empty.
func (r *repo) line(dir, file string, allowed []string) ([]string, error) {
	name := path.Join(dir, file)
	if !slices.Contains(r.files, name) {
		return nil, nil
	}
	b, err := os.ReadFile(path.Join(r.dir, name))
	if err != nil {
		return nil, err
	}
	names := strings.Split(strings.TrimSpace(string(b)), ",")
	for _, n := range names {
		if !slices.Contains(allowed, n) {
			return nil, fmt.Errorf("%s names %q; it takes these, with a comma between: %s", name, n, strings.Join(allowed, ","))
		}
	}
	return names, nil
}

// modules are the folders of the Go modules.
func (r *repo) modules() []string {
	var dirs []string
	for _, p := range r.parts {
		if p.Module != "" {
			dirs = append(dirs, p.Dir)
		}
	}
	return dirs
}

var webTest = regexp.MustCompile(`\.test\.[cm]?[jt]s$`)

// ships reports whether a change to f reaches somebody who uses the part. A text
// does when a program carries it inside itself.
func (r *repo) ships(f string) bool {
	return !strings.HasPrefix(f, ".github/") && !strings.HasSuffix(f, "_test.go") && !webTest.MatchString(f) &&
		!strings.Contains("/"+f, "/testdata/") && (!strings.HasSuffix(f, ".md") || r.embedded(f))
}

var embed = regexp.MustCompile(`(?m)^[ \t]*//go:embed (.+)$`)

func (r *repo) embedded(f string) bool {
	if r.carried == nil {
		r.carried = []string{}
		for _, source := range r.files {
			r.carried = append(r.carried, r.embeds(source)...)
		}
	}
	return slices.ContainsFunc(r.carried, func(pattern string) bool {
		// It may also name a folder above f.
		for name := f; name != "."; name = path.Dir(name) {
			if ok, _ := path.Match(pattern, name); ok {
				return true
			}
		}
		return false
	})
}

// embeds are the patterns a Go file names in //go:embed, from the root of the repository.
func (r *repo) embeds(source string) []string {
	if !strings.HasSuffix(source, ".go") || strings.HasSuffix(source, "_test.go") {
		return nil
	}
	b, err := os.ReadFile(path.Join(r.dir, source))
	if err != nil {
		return nil
	}
	var patterns []string
	for _, line := range embed.FindAllSubmatch(b, -1) {
		for pattern := range strings.FieldsSeq(string(line[1])) {
			patterns = append(patterns, path.Join(path.Dir(source), strings.TrimPrefix(strings.Trim(pattern, "\"`"), "all:")))
		}
	}
	return patterns
}

// changed reports whether p holds something its last version does not.
func (r *repo) changed(p part) (bool, error) {
	last, ok := newest(r.tags, p.prefix(), nil)
	if !ok {
		return true, nil
	}
	files, err := r.shipped(p, last)
	return len(files) > 0, err
}

// shipped are the files of p that changed since last and reach somebody.
func (r *repo) shipped(p part, last tag) ([]string, error) {
	files, err := r.git("diff", "--name-only", "--no-renames", last.name, "HEAD")
	return slices.DeleteFunc(files, func(f string) bool {
		if p.Whole {
			return !r.ships(strings.TrimPrefix(f, ".github/")) || r.owner(f).Package
		}
		return !r.ships(f) || !p.Image && (!r.holds(p, f) || r.onlyTools(last, f))
	}), err
}

// nextTag numbers the next test version of p. After the stable 1.2.0 it is
// 1.3.0-dev.1, before the first stable version 1.0.0-dev.1. A patch belongs to
// the release branch and never comes from here.
func (r *repo) nextTag(p part, start string) (tag, error) {
	n := tag{prefix: p.prefix(), v: [3]int{max(pathMajor(p.Module), 1), 0, 0}}
	if t, ok := newest(r.tags, n.prefix, nil); ok {
		v := t.v
		if t.dev == 0 {
			v = [3]int{t.v[0], t.v[1] + 1, 0}
		}
		n.v = slices.MaxFunc([][3]int{n.v, v}, func(a, b [3]int) int { return slices.Compare(a[:], b[:]) })
	}
	if start != "" {
		s, ok := parseTag("v" + start)
		if !ok || s.v != [3]int{s.v[0], 0, 0} || s.dev != 0 || s.v[0] <= n.v[0] {
			return n, fmt.Errorf("-start %q is not a main version above %d", start, n.v[0])
		}
		n.v = s.v
	}
	if p.Module != "" && !p.Image && max(pathMajor(p.Module), 1) != n.v[0] {
		return n, fmt.Errorf("%s: the module path %s does not fit version %d", p.Dir, p.Module, n.v[0])
	}
	n = r.free(n)
	return n, r.inTheWay(p, n)
}

// free gives n the next test number that nobody has. One that is taken is never made
// again, even when it does not count any more or is called legacy/ now.
func (r *repo) free(n tag) tag {
	for _, t := range r.taken {
		if strings.TrimPrefix(t.prefix, "legacy/") == n.prefix && t.v == n.v {
			n.dev = max(n.dev, t.dev)
		}
	}
	n.dev++
	return n
}

// inTheWay names a version of an earlier name: one that has the number of the stable n,
// and for a Go library each one of its main version, because Go's store offers every tag
// it finds under the new address and keeps it for ever.
func (r *repo) inTheWay(p part, n tag) error {
	for _, t := range r.taken {
		if !r.old[t.name] || t.prefix != n.prefix {
			continue
		}
		if t.v == n.v && t.dev == 0 && n.dev == 0 || p.library() && !p.Image && max(t.v[0], 1) == n.v[0] {
			return fmt.Errorf("%s is out already, under the name before this one: rename it and each other one like it to legacy/%s and so on", t, t)
		}
	}
	return nil
}

// pathMajor is N of a module path that ends in /vN, 0 without one.
func pathMajor(module string) int {
	s, ok := strings.CutPrefix(path.Base(module), "v")
	if n, err := strconv.Atoi(s); ok && err == nil {
		return n
	}
	return 0
}

// tag is one published version: prefix/vX.Y.Z, or with -dev.N a test version.
type tag struct {
	name   string
	prefix string
	v      [3]int
	dev    int // 0 is a stable version
}

func (t tag) String() string {
	s := fmt.Sprintf("%sv%d.%d.%d", t.prefix, t.v[0], t.v[1], t.v[2])
	if t.dev > 0 {
		s += fmt.Sprintf("-dev.%d", t.dev)
	}
	return s
}

func parseTag(name string) (tag, bool) {
	i := strings.LastIndex(name, "/") + 1
	t := tag{name: name, prefix: name[:i]}
	core, dev, isDev := strings.Cut(strings.TrimPrefix(name[i:], "v"), "-dev.")
	n := strings.Split(core, ".")
	if len(n) != 3 {
		return t, false
	}
	for i, s := range n {
		t.v[i], _ = strconv.Atoi(s)
	}
	if isDev {
		t.dev, _ = strconv.Atoi(dev)
	}
	// Written back it must read the same, which refuses every other form.
	return t, t.String() == name && (!isDev || t.dev > 0)
}

// newest is the highest version under prefix that keep accepts; a stable
// version stands above its own test versions.
func newest(tags []tag, prefix string, keep func(tag) bool) (tag, bool) {
	var best tag
	found := false
	for _, t := range tags {
		if t.prefix != prefix || keep != nil && !keep(t) {
			continue
		}
		if !found || compare(t, best) > 0 {
			best, found = t, true
		}
	}
	return best, found
}

func compare(a, b tag) int {
	if c := slices.Compare(a.v[:], b.v[:]); c != 0 {
		return c
	}
	if (a.dev == 0) != (b.dev == 0) {
		if a.dev == 0 {
			return 1
		}
		return -1
	}
	return cmp.Compare(a.dev, b.dev)
}

// list writes names as the JSON list a workflow's matrix reads.
func list(names []string) string {
	b, err := json.Marshal(append([]string{}, names...))
	if err != nil {
		return "[]" // strings always encode
	}
	return string(b)
}
