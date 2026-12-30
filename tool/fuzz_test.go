package main

import (
	"strings"
	"testing"
)

func TestFuzzSplitsAModuleWithManyFuzzTests(t *testing.T) {
	h := newHistory(t)
	h.commit("go.mod", root, "a_test.go", "func TestA(t *testing.T) {}\n", "testdata/b_test.go", "func FuzzB(f *testing.F) {}\n")
	h.want("fuzz=[]\n", "fuzz")
	h.commit("sub/go.mod", nested, "sub/x/a_test.go", strings.Repeat("func FuzzA(f *testing.F) {}\n", 100), "deep/a_test.go", "func FuzzA(f *testing.F) {}\n")
	h.want(`fuzz=[{"dir":".","share":0,"of":1},{"dir":"sub","share":0,"of":1}]`+"\n", "fuzz")
	h.commit("sub/b_test.go", "func FuzzB(f *testing.F) {}\n")
	h.want(`fuzz=[{"dir":".","share":0,"of":1},{"dir":"sub","share":0,"of":2},{"dir":"sub","share":1,"of":2}]`+"\n", "fuzz")
}
