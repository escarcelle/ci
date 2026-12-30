package main

import (
	"encoding/json"
	"fmt"
	"io"
	"os"
	"path"
	"regexp"
	"strings"
)

// share is one job that fuzzes a module: every Of-th fuzz test, from the one numbered Share on.
type share struct {
	Dir   string `json:"dir"`
	Share int    `json:"share"`
	Of    int    `json:"of"`
}

// perJob keeps a job that gives each fuzz test two minutes well below the six hours GitHub allows.
const perJob = 100

var fuzzTest = regexp.MustCompile(`(?m)^func Fuzz\w*\(`)

func fuzz(r *repo, out io.Writer) error {
	tests := map[string]int{}
	for _, f := range r.files {
		if !strings.HasSuffix(f, "_test.go") || strings.Contains("/"+f, "/testdata/") {
			continue
		}
		b, err := os.ReadFile(path.Join(r.dir, f))
		if err != nil {
			return err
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
	b, err := json.Marshal(shares)
	if err != nil {
		return err
	}
	_, err = fmt.Fprintf(out, "fuzz=%s\n", b)
	return err
}
