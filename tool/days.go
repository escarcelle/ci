package main

import (
	"bytes"
	"cmp"
	"encoding/json"
	"fmt"
	"hash/crc32"
	"io"
	"maps"
	"os"
	"path"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"time"
)

// days says what a night does beside the full check: the fuzz tests and the search for
// passwords once a week, the links and the mutation tests once a month. Run 0 stands for one started by hand
// and does it all. The web packages with mutation tests are named each night, because one
// that is too large for a night goes on in the next.
func days(r *repo, repository string, run int64, out io.Writer) error {
	week, month := true, true
	if run != 0 {
		before, err := nightBefore(run)
		if err != nil {
			return err
		}
		week, month = due(repository, before, time.Now())
	}
	shares := []share{}
	if week {
		var err error
		if shares, err = r.fuzz(); err != nil {
			return err
		}
	}
	changed := []mutation{}
	if month {
		var err error
		if changed, err = r.mutations(); err != nil {
			return err
		}
	}
	fuzz, err := json.Marshal(shares)
	if err != nil {
		return err
	}
	mutants, err := json.Marshal(changed)
	if err != nil {
		return err
	}
	packages, err := r.stryker()
	if err != nil {
		return err
	}
	stryker, err := json.Marshal(packages)
	if err != nil {
		return err
	}
	_, err = fmt.Fprintf(out, "week=%t\nfuzz=%s\nlinks=%t\nmutants=%s\nstryker=%s\n", week, fuzz, month, mutants, stryker)
	return err
}

var (
	strykerSettings = regexp.MustCompile(`(^|/)stryker\.config\.[a-z]+$`)
	without         = regexp.MustCompile(`"weekly"\s*:\s*false`)
)

// stryker names the first job of each web package with settings for Stryker. One with a
// stryker.weekly.json that says {"weekly": false} does without.
func (r *repo) stryker() ([]leg, error) {
	packages := []leg{}
	for _, f := range r.files {
		dir := path.Dir(f)
		if !strykerSettings.MatchString(f) || sample.MatchString(f) || slices.ContainsFunc(packages, func(l leg) bool { return l.Dir == dir }) {
			continue
		}
		if b, err := r.read(path.Join(dir, "stryker.weekly.json")); err == nil && without.Match(b) {
			continue
		}
		p, err := r.webPackage(dir)
		if err != nil {
			return nil, fmt.Errorf("%s: %w", f, err)
		}
		legs := p.legs(dir)
		if len(legs) == 0 {
			return nil, fmt.Errorf("%s has no package.json with scripts beside it", f)
		}
		packages = append(packages, legs[0])
	}
	return packages, nil
}

// mutation is one job that changes a module, without the files that Without matches.
type mutation struct {
	Dir     string `json:"dir"`
	Without string `json:"without"`
}

// linesPerJob takes about three hours. 29,000 lines with 3,600 changes took one.
const linesPerJob = 80_000

// mutations names the jobs that change the modules that have tests.
func (r *repo) mutations() ([]mutation, error) {
	jobs := []mutation{}
	for _, p := range r.parts {
		packages, err := r.lines(p)
		if err != nil {
			return nil, err
		}
		for _, without := range spread(packages) {
			jobs = append(jobs, mutation{Dir: p.Dir, Without: without})
		}
	}
	return jobs, nil
}

// lines are the packages of a module, each with a slash at its end, and their size.
// There are none when the module has no tests.
func (r *repo) lines(p part) (map[string]int, error) {
	packages, tested := map[string]int{}, false
	for _, f := range r.files {
		if !strings.HasSuffix(f, ".go") || strings.Contains("/"+f, "/testdata/") || r.owner(f).Dir != p.Dir {
			continue
		}
		if strings.HasSuffix(f, "_test.go") {
			tested = true
			continue
		}
		b, err := r.read(f)
		if err != nil {
			return nil, err
		}
		packages[strings.TrimPrefix(f[:strings.LastIndex(f, "/")+1], p.prefix())] += bytes.Count(b, []byte("\n"))
	}
	if !tested {
		return nil, nil
	}
	return packages, nil
}

// spread puts the packages of a large module into several jobs, the largest first, each
// into the job that has the least so far. A path stands for all that is below it in
// gremlins, so each job is told what the others do: a pattern for their files.
func spread(packages map[string]int) []string {
	sum := 0
	for _, n := range packages {
		sum += n
	}
	if sum == 0 {
		return nil
	}
	if sum <= linesPerJob {
		return []string{""}
	}
	names := slices.SortedFunc(maps.Keys(packages), func(a, b string) int {
		return cmp.Or(cmp.Compare(packages[b], packages[a]), cmp.Compare(a, b))
	})
	load := make([]int, min(len(names), (sum+linesPerJob-1)/linesPerJob))
	others := make([][]string, len(load))
	for _, name := range names {
		own := slices.Index(load, slices.Min(load))
		load[own] += packages[name]
		for i := range others {
			if i != own {
				others[i] = append(others[i], regexp.QuoteMeta(name))
			}
		}
	}
	patterns := make([]string, len(load))
	for i, names := range others {
		if len(names) > 0 {
			patterns[i] = "^(" + strings.Join(names, "|") + ")[^/]*$"
		}
	}
	return patterns
}

// nightBefore is when the timed run before this one began, or long ago without one.
func nightBefore(run int64) (time.Time, error) {
	flow, err := gh("api", fmt.Sprintf("repos/{owner}/{repo}/actions/runs/%d", run), "--jq", ".workflow_id")
	if err != nil {
		return time.Time{}, err
	}
	id, err := strconv.ParseInt(strings.TrimSpace(flow), 10, 64)
	if err != nil {
		return time.Time{}, err
	}
	began, err := gh("api", fmt.Sprintf("repos/{owner}/{repo}/actions/workflows/%d/runs?event=schedule&per_page=10", id),
		"--jq", fmt.Sprintf(`[.workflow_runs[] | select(.id < %d and .conclusion != "cancelled").created_at][0] // "2000-01-01T00:00:00Z"`, run))
	if err != nil {
		return time.Time{}, err
	}
	return time.Parse(time.RFC3339, strings.TrimSpace(began))
}

// due reports whether the repository's day of the week and of the month came since
// the night before, so a night that GitHub left out, or began after midnight, is made
// up for. The name of a repository chooses its days, so that not all begin at once.
func due(repository string, before, now time.Time) (week, month bool) {
	name := int(crc32.ChecksumIEEE([]byte(repository)))
	day := func(t time.Time) time.Time { return t.UTC().Truncate(24 * time.Hour) }
	if earliest := now.AddDate(0, 0, -31); before.Before(earliest) {
		before = earliest
	}
	for d := day(before).AddDate(0, 0, 1); !d.After(day(now)); d = d.AddDate(0, 0, 1) {
		week = week || int(d.Weekday()) == name%7
		month = month || d.Day() == name%28+1
	}
	return week, month
}

// share is one job that fuzzes a module: every Of-th fuzz test, from the one numbered Share on.
type share struct {
	Dir   string `json:"dir"`
	Share int    `json:"share"`
	Of    int    `json:"of"`
}

// perJob keeps a job that gives each fuzz test two minutes well below the six hours GitHub allows.
const perJob = 100

var fuzzTest = regexp.MustCompile(`(?m)^func Fuzz\w*\(`)

// fuzz names the jobs that fuzz the modules.
func (r *repo) fuzz() ([]share, error) {
	tests := map[string]int{}
	for _, f := range r.files {
		if !strings.HasSuffix(f, "_test.go") || strings.Contains("/"+f, "/testdata/") {
			continue
		}
		b, err := os.ReadFile(path.Join(r.dir, f))
		if err != nil {
			return nil, err
		}
		tests[r.owner(f).Dir] += len(fuzzTest.FindAll(b, -1))
	}
	shares := []share{}
	for _, p := range r.parts {
		of := (tests[p.Dir] + perJob - 1) / perJob
		for i := range of {
			shares = append(shares, share{Dir: p.Dir, Share: i, Of: of})
		}
	}
	return shares, nil
}
