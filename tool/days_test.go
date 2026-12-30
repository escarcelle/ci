package main

import (
	"strings"
	"testing"
	"time"
)

func TestDaysSplitsAModuleWithManyFuzzTests(t *testing.T) {
	h := newHistory(t)
	h.commit("go.mod", root, "a_test.go", "func TestA(t *testing.T) {}\n", "testdata/b_test.go", "func FuzzB(f *testing.F) {}\n")
	h.want("week=true\nfuzz=[]\nlinks=true\nmutants=[\".\"]\n", "days", "o/r")
	h.commit("sub/go.mod", nested, "sub/x/a_test.go", strings.Repeat("func FuzzA(f *testing.F) {}\n", 100), "deep/a_test.go", "func FuzzA(f *testing.F) {}\n")
	h.want("week=true\n"+`fuzz=[{"dir":".","share":0,"of":1},{"dir":"sub","share":0,"of":1}]`+"\nlinks=true\nmutants=[\".\",\"sub\"]\n", "days", "o/r")
	h.commit("sub/b_test.go", "func FuzzB(f *testing.F) {}\n")
	h.want("week=true\n"+`fuzz=[{"dir":".","share":0,"of":1},{"dir":"sub","share":0,"of":2},{"dir":"sub","share":1,"of":2}]`+"\nlinks=true\nmutants=[\".\",\"sub\"]\n", "days", "o/r")
}

func TestDueMakesUpForANightThatWasLeftOut(t *testing.T) {
	const repository = "escarcelle/trial-app"
	begin := time.Date(2026, 12, 1, 3, 37, 0, 0, time.UTC)
	count := func(left map[int]bool, late time.Duration) (weeks, months int) {
		before := begin.AddDate(0, 0, -1)
		for i := range 28 {
			if left[i] {
				continue
			}
			now := begin.AddDate(0, 0, i).Add(late)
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
		left map[int]bool
		late time.Duration
	}{
		"each night":                  {},
		"every second night left out": {left: map[int]bool{0: true, 2: true, 4: true, 6: true, 8: true, 10: true, 12: true, 14: true, 16: true, 18: true, 20: true, 22: true, 24: true, 26: true}},
		"after midnight":              {late: 22 * time.Hour},
	} {
		t.Run(name, func(t *testing.T) {
			if weeks, months := count(c.left, c.late); weeks != 4 || months != 1 {
				t.Errorf("in 28 days: %d weeks and %d months, want 4 and 1", weeks, months)
			}
		})
	}
	if week, month := due(repository, time.Time{}, begin); !week || !month {
		t.Error("the first night of a repository does not do both")
	}
	if week, month := due(repository, begin, begin.Add(time.Hour)); week || month {
		t.Error("a second run on the same day does it again")
	}
}
