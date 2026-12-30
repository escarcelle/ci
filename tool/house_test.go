package main

import (
	"strings"
	"testing"
)

const goodNotice = "r\nCopyright 2026 cplieger\nhttps://github.com/o/r\n"

func TestHouseNamesEachBrokenRule(t *testing.T) {
	for name, c := range map[string]struct {
		files []string
		want  []string // the start of each line, up to the text
	}{
		"nothing is broken":          {files: []string{"sub/go.mod", nested, "sub/a.go", "package sub", "sub/LICENSE", "L", "sub/NOTICE", goodNotice}},
		"a block more in the notice": {files: []string{"NOTICE", goodNotice + "\nThe font holds no\nforeign outlines.\n"}},
		"a notice of another repository": {
			files: []string{"NOTICE", "r\nCopyright 2026 cplieger\nhttps://github.com/o/other\n"},
			want:  []string{"NOTICE"},
		},
		"a notice with two blocks more": {files: []string{"NOTICE", goodNotice + "\na\n\nb\n"}, want: []string{"NOTICE"}},
		"a module without its copies": {
			files: []string{"sub/go.mod", nested, "sub/a.go", "package sub", "sub/NOTICE", "another"},
			want:  []string{"sub/LICENSE", "sub/NOTICE"},
		},
		"a module that is only a tool":  {files: []string{"sub/go.mod", "module tool\n", "sub/a.go", "package main"}},
		"a web package without copies":  {files: []string{"web/package.json", `{"name": "@o/r"}`}, want: []string{"web/LICENSE", "web/NOTICE"}},
		"web packages nobody publishes": {files: []string{"web/package.json", `{"name": "x", "private": true}`, "testdata/package.json", `{"name": "y"}`}},
		"pages with a version for a title": {
			files: []string{
				"docs/a.md", "# A\n## Upgrading to v2.0.0\n### since 1.2.3-dev.4\n## v1.0.0\n",
				"docs/migrating.md", "## `v1.0.0-dev.1` to v1.0.0-dev.2\n## v3.3.0\n## The names of the keys\n",
			},
			want: []string{"docs/a.md,line=2", "docs/a.md,line=3", "docs/migrating.md,line=1", "docs/migrating.md,line=2"},
		},
		"a generated file nothing makes": {files: []string{"web/types.gen.ts", "1"}, want: []string{"web/types.gen.ts"}},
		"a generated file and its generator": {
			files: []string{"web/types.gen.ts", "1", "gen/go.mod", "module gen\n\nrequire example.com/go/wiregen/v3 v3.0.0\n", "gen/main.go", "package main"},
		},
		"titles that name no version": {
			files: []string{"docs/a.md", "## From 10.0.0.1 to the server\n## From the start\n```md\n## From v1.0.0\n```\nFrom v1.0.0 on\n", "README.md", "## From v1.0.0\n"},
		},
	} {
		t.Run(name, func(t *testing.T) {
			h := newHistory(t)
			h.commit("go.mod", root, "a.go", "package a", "LICENSE", "L", "NOTICE", goodNotice)
			h.commit(c.files...)
			got, err := h.run("house", "o/r")
			if (err != nil) != (len(c.want) > 0) {
				t.Errorf("error %v, want one: %t", err, len(c.want) > 0)
			}
			var files []string
			for line := range strings.Lines(got) {
				file, _, _ := strings.Cut(strings.TrimPrefix(line, "::error file="), "::")
				files = append(files, file)
			}
			if strings.Join(files, " ") != strings.Join(c.want, " ") {
				t.Errorf("got\n%s\nwant %q", got, c.want)
			}
		})
	}
}
