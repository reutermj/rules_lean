package lean

import (
	"reflect"
	"testing"
)

func TestParseHeader(t *testing.T) {
	for _, tc := range []struct {
		name string
		src  string
		want Header
	}{
		{
			name: "module system with every import kind",
			src: `/-
Copyright (c) 2026. /- nested -/ still a comment
-/
module

prelude
public import Init.Prelude -- trailing comment
import all Init.Core
meta import Init.Meta
public meta import Init.Tactics

public section
def x := 1
`,
			want: Header{IsModule: true, Prelude: true, Imports: []Import{
				{Module: "Init.Prelude", Public: true},
				{Module: "Init.Core", All: true},
				{Module: "Init.Meta", Meta: true},
				{Module: "Init.Tactics", Public: true, Meta: true},
			}},
		},
		{
			name: "plain file",
			src:  "import Lean\nimport «My Project».Basic\n\ndef main : IO Unit := pure ()\n",
			// Outside the module system, every import is exported.
			want: Header{Imports: []Import{
				{Module: "Lean", Public: true},
				{Module: "My Project.Basic", Public: true},
			}},
		},
		{
			name: "public section is not an import",
			src:  "module\n/-! Module doc. -/\npublic section\n",
			want: Header{IsModule: true},
		},
		{
			name: "meta def is not an import",
			src:  "module\nimport A\nmeta def f := 1\n",
			want: Header{IsModule: true, Imports: []Import{{Module: "A"}}},
		},
		{
			name: "empty",
			src:  "",
			want: Header{},
		},
	} {
		t.Run(tc.name, func(t *testing.T) {
			if got := ParseHeader(tc.src); !reflect.DeepEqual(got, tc.want) {
				t.Errorf("ParseHeader() = %+v, want %+v", got, tc.want)
			}
		})
	}
}
