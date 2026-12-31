package main

import (
	"encoding/json"
	"fmt"
	"maps"
	"path"
	"slices"
	"strings"
)

// npmPackage is what a package.json says about the package it publishes.
type npmPackage struct {
	Name       string
	Repository json.RawMessage
	Private    bool
}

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
