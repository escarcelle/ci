package main

import (
	"cmp"
	"encoding/json"
	"errors"
	"fmt"
	"maps"
	"os"
	"path"
	"regexp"
	"slices"
	"strings"
)

// leg is one job for a web package: its checks and tests, or a share of its tests.
type leg struct {
	Dir        string `json:"dir"`
	Node       string `json:"node"`
	Shard      string `json:"shard"` // "2/3", empty for all tests
	Checks     bool   `json:"checks"`
	Browsers   string `json:"browsers"` // "chromium,firefox", empty for none
	Server     string `json:"server"`
	ServerTags string `json:"serverTags"`
}

// webPackage is what ci reads of a package.json.
type webPackage struct {
	Scripts         map[string]string
	DevDependencies map[string]string
	Engines         struct{ Node string }
	Private         bool
	CI              struct {
		Browsers   []string // which its tests need; Chromium when it uses Playwright and names none
		Shards     int      // in how many jobs its tests run
		Server     string   // folder of a Go program its tests start, from the package
		ServerTags string
	}
	// What the ci of cplieger called the same.
	Old            json.RawMessage `json:"cplieger"`
	SSEFixture     json.RawMessage
	SSEFixtureTags json.RawMessage
}

// web names the jobs of the web packages a change touches. A package is a folder
// with a package.json that has scripts. Its tests often read what lies
// beside it, so a change there counts too: for sse/web all of sse, for a package
// at the top the whole repository.
func (r *repo) web(changed []string, all bool) (string, error) {
	legs := []leg{}
	for _, f := range r.files {
		dir := path.Dir(f)
		around := path.Dir(dir)
		near := func(f string) bool { return around == "." || strings.HasPrefix(f, around+"/") }
		if path.Base(f) != packageJSON || strings.Contains("/"+f, "/testdata/") || strings.Contains("/"+f, "/fixtures/") ||
			!all && !slices.ContainsFunc(changed, near) {
			continue
		}
		p, err := r.webPackage(dir)
		if err != nil {
			return "", fmt.Errorf("%s/package.json: %w", dir, err)
		}
		legs = append(legs, p.legs(dir)...)
	}
	slices.SortStableFunc(legs, func(a, b leg) int { return cmp.Compare(a.Dir, b.Dir) })
	b, err := json.Marshal(legs)
	return string(b), err
}

func (r *repo) webPackage(dir string) (webPackage, error) {
	var p webPackage
	b, err := os.ReadFile(path.Join(r.dir, dir, packageJSON))
	if err != nil {
		return p, err
	}
	if err = json.Unmarshal(b, &p); err != nil || len(p.Scripts) == 0 {
		return p, err
	}
	if dir != "." && p.Private && slices.Contains(r.files, packageJSON) && p.packedOnly() {
		p.Scripts = nil
		return p, nil
	}
	if !slices.Contains(r.files, path.Join(dir, lockFile)) {
		return p, errors.New("a package needs its package-lock.json beside it")
	}
	return p, p.complete(func(suffix string) bool {
		return slices.ContainsFunc(r.files, func(f string) bool {
			return strings.HasSuffix(f, suffix) && !sample.MatchString(f) && (dir == "." || strings.HasPrefix(f, dir+"/"))
		})
	})
}

// packedOnly reports whether p has no script but npm's own for packing it. The package at
// the top checks such a folder. A published one needs a job here, which looks at what it offers.
func (p webPackage) packedOnly() bool {
	for s := range p.Scripts {
		if s != "prepack" && s != "prepare" {
			return false
		}
	}
	return true
}

// complete refuses a package of which a check would be missing without a word.
func (p webPackage) complete(has func(suffix string) bool) error {
	names := slices.Collect(maps.Keys(p.Scripts))
	lint := func(s string) bool {
		return p.Scripts[s] != "" && (s == "lint" || strings.HasPrefix(s, "lint:") && s != "lint:fix")
	}
	switch {
	case p.Old != nil || p.SSEFixture != nil || p.SSEFixtureTags != nil:
		return errors.New(`cplieger.browsers, cplieger.vitestShards, sseFixture and sseFixtureTags are called ci.browsers, ci.shards, ci.server and ci.serverTags here`)
	case p.Scripts["typecheck"] == "" || p.Scripts["test"] == "" || !slices.ContainsFunc(names, lint):
		return errors.New("a package needs the scripts typecheck, lint and test")
	}
	for suffix, program := range map[string]string{".css": "stylelint", ".html": "html-validate"} {
		if has(suffix) && !slices.ContainsFunc(names, func(s string) bool { return lint(s) && strings.Contains(p.Scripts[s], program) }) {
			return fmt.Errorf("it has %s files, and no lint script runs %s over them", suffix, program)
		}
	}
	return p.settings()
}

func (p webPackage) settings() error {
	if p.CI.Shards > 1 && strings.ContainsAny(p.Scripts["test"], ";&|") {
		return errors.New("with ci.shards the script test is one command; what follows the tests goes into posttest")
	}
	for _, b := range p.CI.Browsers {
		if !browser(b) {
			return fmt.Errorf("ci.browsers names %q; there are chromium, firefox and webkit", b)
		}
	}
	return nil
}

func browser(b string) bool { return b == "chromium" || b == "firefox" || b == "webkit" }

var version = regexp.MustCompile(`\d+(\.\d+){0,2}`)

// legs are the jobs of p. The oldest Node.js it promises runs its tests too.
func (p webPackage) legs(dir string) []leg {
	if len(p.Scripts) == 0 {
		return nil
	}
	browsers := p.CI.Browsers
	for _, d := range []string{"playwright", "@playwright/test", "@vitest/browser-playwright"} {
		if p.DevDependencies[d] != "" && len(browsers) == 0 {
			browsers = []string{"chromium"}
		}
	}
	nodes := []string{"lts/*"}
	if oldest := version.FindString(p.Engines.Node); oldest != "" {
		nodes = append(nodes, oldest)
	}
	var legs []leg
	for i, node := range nodes {
		for s := range max(p.CI.Shards, 1) {
			l := leg{
				Dir: dir, Node: node, Checks: i == 0 && s == 0,
				Browsers: strings.Join(browsers, ","), Server: p.CI.Server, ServerTags: p.CI.ServerTags,
			}
			if p.CI.Shards > 1 {
				l.Shard = fmt.Sprintf("%d/%d", s+1, p.CI.Shards)
			}
			legs = append(legs, l)
		}
	}
	return legs
}
