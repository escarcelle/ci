package main

import (
	"os"
	"strings"
	"testing"
)

const goodNotice = "r\nCopyright 2026 cplieger\nhttps://github.com/o/r\n"

func TestHouseNamesEachBrokenRule(t *testing.T) {
	apache, err := os.ReadFile("../LICENSE")
	if err != nil {
		t.Fatal(err)
	}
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
		"a library with lines that hold for us alone": {
			files: []string{"sub/go.mod", nested + "\n\treplace a.b/c => ../c\n\nexclude(\n\ta.b/d v1.0.0\n)\n\nrequire (\n\treplace.example/x v1.0.0\n)\n", "sub/a.go", "package sub", "sub/LICENSE", "L", "sub/NOTICE", goodNotice},
			want:  []string{"sub/go.mod", "sub/go.mod"},
		},
		"a module that is only a tool": {files: []string{"sub/go.mod", "module tool\n", "sub/a.go", "package main"}},
		"a web package without copies": {
			files: []string{"web/package.json", `{"name": "@o/r", "repository": {"url": "git+https://github.com/o/r.git", "directory": "web"}}`},
			want:  []string{"web/LICENSE", "web/NOTICE"},
		},
		"a font with a licence of its own": {
			files: []string{
				"LICENSE", "Mozilla Public License Version 2.0\n...",
				"font/package.json", `{"name": "@o/r-font", "license": "Apache-2.0", "repository": {"url": "git+https://github.com/o/r.git", "directory": "font"}}`,
				"font/LICENSE", string(apache), "font/NOTICE", goodNotice,
			},
		},
		"packages whose licence is not the one they name": {
			files: []string{
				"LICENSE", "Mozilla Public License Version 2.0\n...",
				"a/package.json", `{"name": "@o/a", "license": "MPL-2.0", "repository": {"url": "git+https://github.com/o/r.git", "directory": "a"}}`,
				"a/LICENSE", "Mozilla Public License Version 2.0\n... changed", "a/NOTICE", goodNotice,
				"b/package.json", `{"name": "@o/b", "license": "Apache-2.0", "repository": {"url": "git+https://github.com/o/r.git", "directory": "b"}}`,
				"b/LICENSE", "MIT License", "b/NOTICE", goodNotice,
				"c/package.json", `{"name": "@o/c", "repository": {"url": "git+https://github.com/o/r.git", "directory": "c"}}`,
				"c/LICENSE", string(apache), "c/NOTICE", goodNotice,
				"d/package.json", `{"name": "@o/d", "license": "Apache-2.0", "repository": {"url": "git+https://github.com/o/r.git", "directory": "d"}}`,
				"d/LICENSE", string(apache[:len(apache)/2]), "d/NOTICE", goodNotice,
				"e/package.json", `{"name": "@o/e", "license": "Apache-2.0", "repository": {"url": "git+https://github.com/o/r.git", "directory": "e"}}`,
				"e/LICENSE", "Mozilla Public License Version 2.0\n...", "e/NOTICE", goodNotice,
			},
			want: []string{"a/LICENSE", "b/LICENSE", "c/LICENSE", "d/LICENSE", "e/LICENSE"},
		},
		"web packages npm would refuse": {
			files: []string{
				"package.json", lib,
				"a/package.json", `{"name": "@o/a", "repository": "github:o/r"}`, "a/LICENSE", "L", "a/NOTICE", goodNotice,
				"b/package.json", `{"name": "@o/b", "repository": {"url": "git+https://github.com/o/r.git"}}`, "b/LICENSE", "L", "b/NOTICE", goodNotice,
				"c/package.json", `{"name": "c", "repository": {"url": "git+https://github.com/o/r.git", "directory": "c"}}`, "c/LICENSE", "L", "c/NOTICE", goodNotice,
			},
			want: []string{"a/package.json", "b/package.json", "c/package.json"},
		},
		"web packages nobody publishes": {files: []string{"web/package.json", `{"name": "x", "private": true}`, "testdata/package.json", `{"name": "y"}`}},
		"pages with a version for a title": {
			files: []string{
				"docs/a.md", "# A\n## Upgrading to v2.0.0\n```x``` y\n### since 1.2.3-dev.4\n## v1.0.0\n",
				"docs/migrating.md", "## `v1.0.0-dev.1` to v1.0.0-dev.2\n## v3.3.0\n## The names of the keys\n",
			},
			want: []string{"docs/a.md,line=2", "docs/a.md,line=4", "docs/migrating.md,line=1", "docs/migrating.md,line=2"},
		},
		"names of variables as envx wants them": {
			files: []string{
				"a.go", "package main\n\nimport \"a.b/core/envx\"\n\n// envx.K\nvar k = envx.K(\"A\") /* envx.K */\n\nvar o, err = (envx.KeyOf)(\"A_\", \"envx.K\")\n\nvar u envx.Key\n",
				"b.go", "package main\n\nimport \"a.b/other\"\n\nvar f = other.K // no /envx\n",
				"testdata/c.go", "package c\n\nimport \"a.b/core/envx\"\n\nvar f = envx.K\n",
			},
		},
		"names of variables that could be any text": {
			files: []string{
				"a.go", "package main\n\nimport (e \"a.b/envx/v3\"; . \"a.b/core/envx\")\n\nvar f, g = e.K, e.KeyOf\n",
				"b_test.go", "package main\n\nimport \"a.b/core/v2/envx\"\n\nvar l = []any{\n\t\"https://a.b\", envx.K,\n}\n\nvar k = adapt(envx.KeyOf, text)\n",
			},
			want: []string{"a.go,line=3", "a.go,line=5", "a.go,line=5", "b_test.go,line=6", "b_test.go,line=9"},
		},
		"a generated file nothing makes": {files: []string{"web/types.gen.ts", "1"}, want: []string{"web/types.gen.ts"}},
		"a generated file and its generator": {
			files: []string{"web/types.gen.ts", "1", "gen/main.go", "package main\n\nimport (\n\t\"example.com/go/wiregen/v3\"\n)\n"},
		},
		"a generated file and another use of wiregen": {
			files: []string{
				"web/types.gen.ts", "1", "main.go", "package main\n\nimport \"example.com/go/wiregen/v3/apiversion\"\n",
				"cmd/x/main.go", "package main\n\n//go:generate go run ./cmd/wiregen\n",
				"gen/main.go", "//go:build gen\n\npackage main\n\nimport \"example.com/go/wiregen/v3\"\n",
			},
			want: []string{"web/types.gen.ts"},
		},
		"a generated file whose generator is only tried": {
			files: []string{
				"web/types.gen.ts", "1", "testdata/gen/main.go", "package main\n\nimport \"example.com/go/wiregen/v3\"\n",
				"gen/main_test.go", "package main\n\nimport \"example.com/go/wiregen/v3\"\n",
			},
			want: []string{"web/types.gen.ts"},
		},
		"a page with several comparisons in a line": {
			files: []string{"docs/migrating.md", "`git diff v1.0.0..v1.0.0` or `git diff v1.0.0..v9.0.0` or `git diff v1.0.0..v1.0.0`\n"},
			want:  []string{"docs/migrating.md,line=1"},
		},
		"a title behind a block that looks closed": {
			files: []string{"docs/a.md", "```\n```sh\n## From v1.0.0\n```\n## Since v1.0.0\n"},
			want:  []string{"docs/a.md,line=5"},
		},
		"a file of another tool in what is served": {files: []string{"static/buf.gen.yaml", "1"}},
		"pages about versions that are not out": {
			files: []string{
				"docs/changes/v1.0.0.md", "", "docs/changes/v1.0.1-dev.1.md", "", "docs/changes/1.0.0-dev.9.md", "", "docs/plan.md", "",
				"docs/migrating.md", "`git diff v1.0.0...v1.0.1 -- x`\n```sh\ngit diff --stat 'refs/tags/v1.0.0'..HEAD\ngit diff sub/v0.1.0..<new tag>\n```\n`git diff <old tag>..<new tag>`\nRun git diff v1.0.0..v9.9.9. Or (git diff v1.0.0..v1.0.0).\n",
				"sub/docs/v0.1.0.md", "",
			},
			want: []string{"docs/changes/v1.0.1-dev.1.md", "docs/migrating.md,line=1", "docs/migrating.md,line=4", "docs/migrating.md,line=7"},
		},
		"titles that name no version": {
			files: []string{"docs/a.md", "## From 10.0.0.1 to the server\n## From the start\n````md\n```\n## From v1.0.0\n```\n## Since v1.0.0\n````\nFrom v1.0.0 on\n", "README.md", "## From v1.0.0\n"},
		},
	} {
		t.Run(name, func(t *testing.T) {
			h := newHistory(t)
			h.commit("go.mod", root, "a.go", "package a", "LICENSE", "L", "NOTICE", goodNotice)
			base := h.commit("docs/migrating.md", "# Moving\n## v0.1.0\n", "docs/old.md", strings.Repeat("a line\n", 20))
			h.git("tag", "v1.0.0")
			h.commit(c.files...)
			got, err := h.run("house", "-base", base, "o/r")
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

func TestHouseReadsOnlyWhatARequestAdds(t *testing.T) {
	h := newHistory(t)
	h.commit("go.mod", root, "a.go", "package a", "LICENSE", "L", "NOTICE", goodNotice)
	h.git("tag", "v1.0.0")
	long := strings.Repeat("a line\n", 20)
	base := h.commit("docs/migrating.md", "# Moving\n## v0.1.0\n"+long, "docs/a.md", "## From v0.1.0\n"+long)
	h.commit(`"a"	b.txt`, "1\n2\n", "docs/café.md", "# A\n")
	h.git("mv", "docs/a.md", "docs/v2.0.0.md")
	h.commit("docs/migrating.md", "# Moving\n## v0.1.0\n"+long+"## v0.2.0\n")
	got, err := h.run("house", "-base", base, "o/r")
	if err == nil || strings.Count(got, "\n") != 2 || !strings.Contains(got, "docs/migrating.md,line=23::") || !strings.Contains(got, "docs/v2.0.0.md::") {
		t.Errorf("got\n%s\n%v, want the new title and the new name alone", got, err)
	}
	if got, err := h.run("house", "o/r"); err != nil {
		t.Errorf("without a base: %s, %v", got, err)
	}
}
