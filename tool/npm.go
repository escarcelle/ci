package main

import (
	"encoding/json"
	"fmt"
	"maps"
	"net/http"
	"net/url"
	"os"
	"path"
	"reflect"
	"slices"
	"strings"
	"time"
)

// npmPackage is what a package.json says about the package it publishes.
type npmPackage struct {
	Name       string
	Scripts    map[string]string
	Repository json.RawMessage
	License    any // an object in old packages
	Private    bool
}

// built reports whether npm runs a script of the package before it packs it.
func (p npmPackage) built() bool { return p.Scripts["prepack"] != "" || p.Scripts["prepare"] != "" }

// sent is an npm package under the number this run gives it. Tag is the name npm
// keeps for the newest of its kind, such as latest.
type sent struct {
	Dir     string `json:"dir"`
	Name    string `json:"name"`
	Version string `json:"version"`
	Tag     string `json:"tag"`
}

// loadPackages finds the npm packages that are published. One inside a Go module or an
// image goes out with it, under its number. Any other is a part with numbers of its own.
// A repository that has nothing else is numbered as a whole.
func (r *repo) loadPackages() error {
	r.npm = map[string]npmPackage{}
	for _, f := range r.files {
		if path.Base(f) != packageJSON || sample.MatchString(f) {
			continue
		}
		if err := r.loadPackage(f); err != nil {
			return fmt.Errorf("%s: %w", f, err)
		}
	}
	if _, top := r.npm["."]; !top && !slices.ContainsFunc(r.parts, part.published) {
		r.parts = append(r.parts, part{Dir: ".", Whole: true})
	}
	for _, dir := range r.npmFolders() {
		if _, ok := r.around(dir); !ok {
			r.parts = append(r.parts, part{Dir: dir, Package: true})
		}
	}
	return nil
}

// loadPackage keeps the package of f when it is published: it has a name and is not private.
func (r *repo) loadPackage(f string) error {
	b, err := r.read(f)
	if err != nil {
		return err
	}
	var p npmPackage
	if unread := json.Unmarshal(b, &p); unread != nil {
		return unread
	}
	if p.Name != "" && !p.Private {
		r.npm[path.Dir(f)] = p
	}
	return nil
}

func (r *repo) npmFolders() []string { return slices.Sorted(maps.Keys(r.npm)) }

// around is the Go module or image a package in dir belongs to.
func (r *repo) around(dir string) (part, bool) {
	var best part
	found := false
	for _, p := range r.parts {
		if (p.Image || p.library()) && strings.HasPrefix(dir+"/", p.prefix()) && (!found || len(p.prefix()) > len(best.prefix())) {
			best, found = p, true
		}
	}
	return best, found
}

// holds reports whether f belongs to p: it lies in p's folder, or in a package that goes
// out with p. Such a package often has a go.mod that only keeps it out of the module.
func (r *repo) holds(p part, f string) bool {
	if r.owner(f).Dir == p.Dir {
		return true
	}
	return slices.ContainsFunc(r.npmFolders(), func(dir string) bool {
		a, ok := r.around(dir)
		return ok && a.Dir == p.Dir && strings.HasPrefix(f, dir+"/")
	})
}

// sends are the packages that go out with version t of p.
func (r *repo) sends(p part, t tag, name string) []sent {
	var all []sent
	for _, dir := range r.npmFolders() {
		if a, ok := r.around(dir); ok && a.Dir == p.Dir || !ok && dir == p.Dir {
			all = append(all, sent{Dir: dir, Name: r.npm[dir].Name, Version: strings.TrimPrefix(t.String(), t.prefix+"v"), Tag: name})
		}
	}
	return all
}

// onlyTools reports whether a change to f since last reaches nobody who installs the
// package it belongs to: npm leaves the lock file out, and devDependencies and overrides
// count only where the package is worked on. In a package that is built they count.
func (r *repo) onlyTools(last tag, f string) bool {
	p, ok := r.npm[path.Dir(f)]
	if !ok || p.built() {
		return false
	}
	if path.Base(f) == lockFile {
		return true
	}
	if path.Base(f) != packageJSON {
		return false
	}
	then, err := r.git("show", last.name+":"+f)
	if err != nil {
		return false // it is new
	}
	now, err := r.read(f)
	if err != nil {
		return false
	}
	return reflect.DeepEqual(shown([]byte(strings.Join(then, "\n"))), shown(now))
}

// shown is a package.json without what matters to its own tools alone.
func shown(b []byte) map[string]any {
	var fields map[string]any
	if json.Unmarshal(b, &fields) != nil {
		return map[string]any{string(b): nil}
	}
	delete(fields, "devDependencies")
	delete(fields, "overrides")
	return fields
}

var (
	npmjs = "https://registry.npmjs.org/"
	pause = 5 * time.Second // before npm is asked again
)

// onNpm asks npm whether it has a package, or with a version this one.
func onNpm(name, version string) (bool, error) {
	c := http.Client{Timeout: 20 * time.Second}
	address := npmjs + url.PathEscape(name)
	if version != "" {
		address += "/" + version
	}
	var last error
	for try := range 3 {
		time.Sleep(time.Duration(try) * pause)
		resp, err := c.Get(address) //nolint:noctx // one request with a timeout
		if err != nil {
			last = err
			continue
		}
		_ = resp.Body.Close()
		switch resp.StatusCode {
		case http.StatusOK:
			return true, nil
		case http.StatusNotFound:
			return false, nil
		}
		last = fmt.Errorf("npm answers %s for %s", resp.Status, address)
	}
	return false, last
}

// owed reports whether npm lacks a package of p's newest test version: the run that made
// the number broke off and a newer commit came, or the package was made there only later.
// It is made up for once. When npm refuses that number too, somebody has to look, and
// again asks for one more.
func (r *repo) owed(p part, again bool) (bool, error) {
	last, ok := newest(r.tags, p.prefix(), nil)
	if !ok || last.dev == 0 {
		return false, nil
	}
	before, ok := newest(r.tags, p.prefix(), func(t tag) bool { return compare(t, last) < 0 })
	if ok && !again {
		if files, err := r.shipped(p, before); err != nil || len(files) == 0 {
			return false, err
		}
	}
	return slices.ContainsFunc(r.sends(p, last, ""), lacking), nil
}

// lacking reports whether npm knows a package and not this version of it. No answer is no
// reason to hold up what has nothing to do with npm: the next run asks again.
func lacking(s sent) bool {
	there, err := onNpm(s.Name, s.Version)
	if err == nil && !there {
		there, err = onNpm(s.Name, "")
		if err == nil {
			return there
		}
	}
	if err != nil {
		fmt.Fprintf(os.Stderr, "::warning::Whether npm has %s %s is not known: %v\n", s.Name, s.Version, err)
	}
	return false
}

// known refuses a stable version of p while npm lacks one of its packages, since only an
// owner can make the first version there.
func (r *repo) known(p part, t tag) error {
	for _, s := range r.sends(p, t, "") {
		there, err := onNpm(s.Name, "")
		if err != nil {
			return err
		}
		if !there {
			return fmt.Errorf("%s is not on npm yet, an owner makes its first version there by hand", s.Name)
		}
	}
	return nil
}

// origins names each package npm would refuse, or show without its source: npm compares
// the address in the package with the repository that sends it.
func (r *repo) origins(repository string) []string {
	var faults []string
	for _, dir := range r.npmFolders() {
		p := r.npm[dir]
		file := path.Join(dir, packageJSON)
		if scope := "@" + path.Dir(repository) + "/"; !strings.HasPrefix(p.Name, scope) {
			faults = append(faults, fault(file, "The name of a package that is published begins with %s; one that is not says \"private\": true", scope))
		}
		var from struct{ URL, Directory string }
		_ = json.Unmarshal(p.Repository, &from) // the short form is a fault as well
		if want := "git+https://github.com/" + repository + ".git"; from.URL != want || path.Clean(from.Directory) != dir {
			faults = append(faults, fault(file, "npm needs \"repository\" with the url %q and, below the top, the directory %q", want, dir))
		}
	}
	return faults
}
