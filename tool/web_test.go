package main

import (
	"fmt"
	"strings"
	"testing"
)

const scripts = `"scripts": {"typecheck": "tsc", "lint:eslint": "eslint .", "lint:fix": "eslint . --fix", "test": "vitest --run"}`

func jobs(legs ...string) string {
	unused := "[]"
	if len(legs) > 0 {
		unused = `["."]`
	}
	return "modules=[]\nsystems=[]\nweb=[" + strings.Join(legs, ",") + "]\nunused=" + unused + "\nimage=false\nshell=false\nalerts=false\ntexts=false\n"
}

func job(dir, node, shard string, checks bool, browsers, server, tags string) string {
	return fmt.Sprintf(`{"dir":%q,"node":%q,"shard":%q,"checks":%t,"browsers":%q,"server":%q,"serverTags":%q}`, dir, node, shard, checks, browsers, server, tags)
}

func TestPlanNamesTheJobsOfWebPackages(t *testing.T) {
	h := newHistory(t)
	base := h.commit("a/web/package.json", `{"devDependencies": {"playwright": "1"}, `+scripts+"}", "a/web/package-lock.json", "{}",
		"b/big/package.json", `{"engines": {"node": ">=22.3"}, "ci": {"shards": 2, "browsers": ["chromium", "webkit"], "server": "b/srv", "serverTags": "x"}, `+scripts+"}", "b/big/package-lock.json", "{}",
		"tool/package.json", `{"private": true}`,
		"a/testdata/package.json", "{"+scripts+"}")
	web := job("a/web", "lts/*", "", true, "chromium", "", "")
	big := []string{
		job("b/big", "lts/*", "1/2", true, "chromium,webkit", "b/srv", "x"), job("b/big", "lts/*", "2/2", false, "chromium,webkit", "b/srv", "x"),
		job("b/big", "22.3", "1/2", false, "chromium,webkit", "b/srv", "x"), job("b/big", "22.3", "2/2", false, "chromium,webkit", "b/srv", "x"),
	}
	h.want(jobs(append([]string{web}, big...)...), "plan")
	c := h.commit("a/web/src/a.ts", "1")
	h.want(jobs(web), "plan", "-base", base)
	d := h.commit("a/server.go", "package a") // beside the package: its tests may start it
	h.want(jobs(web), "plan", "-base", c)
	h.commit("other.txt", "1")
	h.want(jobs(), "plan", "-base", d)
}

func TestPlanRunsAPackageAtTheTopWithEveryChange(t *testing.T) {
	h := newHistory(t)
	base := h.commit("static-src/package.json", "{"+scripts+"}", "static-src/package-lock.json", "{}")
	h.commit("static/index.html", "1")
	h.want(jobs(job("static-src", "lts/*", "", true, "", "", "")), "plan", "-base", base)
}

func TestPlanLeavesAPackageThatIsOnlyPackedToTheOneAtTheTop(t *testing.T) {
	h := newHistory(t)
	h.commit("pages/package.json", `{"private": true, "scripts": {"prepack": "tsc", "prepare": "tsc"}}`)
	h.refused("none at the top", "plan")
	h.commit("package.json", "{"+scripts+"}", "package-lock.json", "{}")
	h.want(jobs(job(".", "lts/*", "", true, "", "", "")), "plan")
	h.commit("pages/package.json", `{"private": true, "scripts": {"prepack": "tsc", "test": "vitest --run"}}`)
	h.refused("one with tests", "plan")
	h.commit("pages/package.json", `{"scripts": {"prepack": "tsc"}}`)
	h.refused("one that is published", "plan")
}

func TestPlanRefusesAWebPackageThatLacksAWord(t *testing.T) {
	without := func(s string) string { return "{" + strings.Replace(scripts, s, "", 1) + "}" }
	for name, files := range map[string][]string{
		"no typecheck":        {"package.json", without(`"typecheck": "tsc", `)},
		"no lint":             {"package.json", without(`"lint:eslint": "eslint .", `)},
		"an empty lint":       {"package.json", "{" + strings.Replace(scripts, "eslint .", "", 1) + "}"},
		"no test":             {"package.json", without(`, "test": "vitest --run"`)},
		"stylesheets alone":   {"package.json", without(""), "css/a.css", "a{}"},
		"pages alone":         {"package.json", without(""), "demo/a.html", "<p>"},
		"the old browsers":    {"package.json", `{"cplieger": {"browsers": ["firefox"]}, ` + scripts + "}"},
		"the old server":      {"package.json", `{"sseFixture": "x", ` + scripts + "}"},
		"an unknown browser":  {"package.json", `{"ci": {"browsers": ["--help"]}, ` + scripts + "}"},
		"shards of two steps": {"package.json", `{"ci": {"shards": 2}, "scripts": {"typecheck": "tsc", "lint": "eslint .", "test": "vitest --run && report"}}`},
	} {
		h := newHistory(t)
		h.commit(append(files, "package-lock.json", "{}")...)
		h.refused(name, "plan")
	}
	h := newHistory(t)
	h.commit("package.json", "{"+scripts+"}")
	h.refused("no lock file", "plan")
	h = newHistory(t)
	h.commit("package.json", "{"+strings.Replace(scripts, `"lint:fix"`, `"lint:css": "stylelint css && html-validate .", "lint:fix"`, 1)+"}", "css/a.css", "a{}", "a.html", "<p>", "package-lock.json", "{}")
	h.want(jobs(job(".", "lts/*", "", true, "", "", "")), "plan")
	h = newHistory(t)
	h.commit("package.json", `{"ci": {"shards": 1}, "scripts": {"typecheck": "tsc", "lint": "eslint .", "test": "vitest --run && report"}}`, "package-lock.json", "{}")
	h.want(jobs(job(".", "lts/*", "", true, "", "", "")), "plan")
}
