package main

import (
	"encoding/json"
	"fmt"
	"hash/crc32"
	"io"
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
// and does it all.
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
	b, err := json.Marshal(shares)
	if err != nil {
		return err
	}
	var tested []string
	if month {
		tested = r.tested()
	}
	_, err = fmt.Fprintf(out, "week=%t\nfuzz=%s\nlinks=%t\nmutants=%s\n", week, b, month, list(tested))
	return err
}

// tested are the modules that have tests.
func (r *repo) tested() []string {
	var dirs []string
	for _, p := range r.parts {
		if p.Code && slices.ContainsFunc(r.files, func(f string) bool {
			return strings.HasSuffix(f, "_test.go") && !sample.MatchString(f) && r.owner(f).Dir == p.Dir
		}) {
			dirs = append(dirs, p.Dir)
		}
	}
	return dirs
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
