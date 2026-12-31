package main

import (
	"fmt"
	"regexp"
	"strings"
	"testing"
	"time"
)

func TestDaysSplitsAModuleWithManyFuzzTests(t *testing.T) {
	h := newHistory(t)
	h.commit("go.mod", root, "a_test.go", "func TestA(t *testing.T) {}\n", "testdata/b_test.go", "func FuzzB(f *testing.F) {}\n")
	h.want("week=true\nfuzz=[]\nlinks=true\nmutants=[]\nstryker=[]\n", "days", "o/r")
	h.commit("sub/go.mod", nested, "sub/x/a_test.go", strings.Repeat("func FuzzA(f *testing.F) {}\n", 100), "deep/a_test.go", "func FuzzA(f *testing.F) {}\n")
	h.want("week=true\n"+`fuzz=[{"dir":".","share":0,"of":1},{"dir":"sub","share":0,"of":1}]`+"\nlinks=true\nmutants=[]\nstryker=[]\n", "days", "o/r")
	h.commit("sub/b_test.go", "func FuzzB(f *testing.F) {}\n")
	h.want("week=true\n"+`fuzz=[{"dir":".","share":0,"of":1},{"dir":"sub","share":0,"of":2},{"dir":"sub","share":1,"of":2}]`+"\nlinks=true\nmutants=[]\nstryker=[]\n", "days", "o/r")
}

func TestDaysSpreadsALargeModuleOverSeveralMutationJobs(t *testing.T) {
	h := newHistory(t)
	code := func(lines int) string { return strings.Repeat("\n", lines) }
	h.commit("go.mod", root, "a.go", code(10), "x/a.go", code(20), "x/a_test.go", "", "testdata/b.go", code(100_000),
		"sub/go.mod", nested, "sub/a.go", code(10))
	h.want("week=true\nfuzz=[]\nlinks=true\n"+`mutants=[{"dir":".","without":""}]`+"\nstryker=[]\n", "days", "o/r")
	h.commit("sub/big/a.go", code(20_000), "sub/big/b.go", code(30_000), "sub/big/deep/a.go", code(30_000), "sub/small/a.go", code(20_000), "sub/a_test.go", "")
	h.want("week=true\nfuzz=[]\nlinks=true\n"+`mutants=[{"dir":".","without":""},{"dir":"sub","without":"^(big/deep/|small/)[^/]*$"},{"dir":"sub","without":"^(big/|)[^/]*$"}]`+"\nstryker=[]\n", "days", "o/r")
}

func TestDaysNamesTheWebPackagesWithStryker(t *testing.T) {
	h := newHistory(t)
	page := `{"scripts": {"typecheck": "tsc", "lint": "eslint .", "test": "vitest run"}, "devDependencies": {"playwright": "1.0.0"}, "ci": {"shards": 3}}`
	h.commit("web/package.json", page, "web/package-lock.json", "{}", "web/stryker.config.json", "{}", "web/stryker.config.mjs", "",
		"out/package.json", page, "out/package-lock.json", "{}", "out/stryker.config.json", "{}", "out/stryker.weekly.json", `{ "weekly": false }`,
		"testdata/stryker.config.json", "{}")
	h.want("week=true\nfuzz=[]\nlinks=true\nmutants=[]\n"+
		`stryker=[{"dir":"web","node":"lts/*","shard":"1/3","checks":true,"browsers":"chromium","server":"","serverTags":""}]`+"\n", "days", "o/r")
}

func TestSpreadGivesEachPackageToOneJob(t *testing.T) {
	packages := map[string]int{"": 70_000, "a/": 90_000, "a/b/": 1, "a.b/": 40_000, "a/b/c/": 60_000, "d/": 20_000}
	jobs := spread(packages)
	if len(jobs) != 4 {
		t.Fatalf("%d jobs, want 4: %q", len(jobs), jobs)
	}
	for name := range packages {
		n := 0
		for _, without := range jobs {
			if !regexp.MustCompile(without).MatchString(name + "x.go") {
				n++
			}
		}
		if n != 1 {
			t.Errorf("%d jobs change the package %q, want 1: %q", n, name, jobs)
		}
	}
	if jobs := spread(map[string]int{"a/": linesPerJob, "b/": linesPerJob - 1, "c/": 1}); len(jobs) != 2 {
		t.Errorf("%d jobs for exactly two full ones: %q", len(jobs), jobs)
	}
	if jobs := spread(map[string]int{"": 200_000}); len(jobs) != 1 || jobs[0] != "" {
		t.Errorf("one large package: %q, want one job that leaves nothing out", jobs)
	}
}

func TestDueMakesUpForANightThatWasLeftOut(t *testing.T) {
	const repository = "escarcelle/trial-app"
	begin := time.Date(2026, 12, 1, 3, 37, 0, 0, time.UTC)
	count := func(left map[int]bool, late, uneven time.Duration) (weeks, months int) {
		before := begin.AddDate(0, 0, -1)
		for i := range 28 {
			if left[i] {
				continue
			}
			now := begin.AddDate(0, 0, i).Add(late - time.Duration(i%2)*uneven)
			week, month := due(repository, before, now)
			if week {
				weeks++
			}
			if month {
				months++
			}
			before = now
		}
		return weeks, months
	}
	for name, c := range map[string]struct {
		left         map[int]bool
		late, uneven time.Duration
	}{
		"each night":                  {},
		"every second night left out": {left: map[int]bool{0: true, 2: true, 4: true, 6: true, 8: true, 10: true, 12: true, 14: true, 16: true, 18: true, 20: true, 22: true, 24: true, 26: true}},
		"after midnight":              {late: 22 * time.Hour},
		"now earlier and now later":   {late: time.Hour, uneven: 35 * time.Minute},
	} {
		t.Run(name, func(t *testing.T) {
			if weeks, months := count(c.left, c.late, c.uneven); weeks != 4 || months != 1 {
				t.Errorf("in 28 days: %d weeks and %d months, want 4 and 1", weeks, months)
			}
		})
	}
	for i := range 60 {
		name, months := fmt.Sprintf("escarcelle/%d", i), 0
		for day := range 31 {
			if _, month := due(name, begin.AddDate(0, 0, day-1), begin.AddDate(0, 0, day)); month {
				months++
			}
		}
		if months != 1 {
			t.Errorf("%s has %d days in a month, want 1", name, months)
		}
	}
	if week, month := due(repository, time.Time{}, begin); !week || !month {
		t.Error("the first night of a repository does not do both")
	}
	if week, month := due(repository, begin, begin.Add(time.Hour)); week || month {
		t.Error("a second run on the same day does it again")
	}
}
