package lean

import (
	"encoding/json"
	"os"
	"reflect"
	"testing"
)

// TestCorpus runs the corpus shared with the Starlark parser (lean/private/header/corpus.json).
func TestCorpus(t *testing.T) {
	data, err := os.ReadFile("../lean/private/header/corpus.json")
	if err != nil {
		t.Fatal(err)
	}
	var cases []struct {
		Name     string            `json:"name"`
		Src      string            `json:"src"`
		IsModule bool              `json:"is_module"`
		Prelude  bool              `json:"prelude"`
		Imports  map[string]string `json:"imports"`
	}
	if err := json.Unmarshal(data, &cases); err != nil {
		t.Fatal(err)
	}
	for _, tc := range cases {
		t.Run(tc.Name, func(t *testing.T) {
			got := ParseHeader(tc.Src)
			if got.IsModule != tc.IsModule || got.Prelude != tc.Prelude || !reflect.DeepEqual(got.Imports, tc.Imports) {
				t.Errorf("ParseHeader() = %+v, want is_module=%v prelude=%v imports=%v", got, tc.IsModule, tc.Prelude, tc.Imports)
			}
		})
	}
}
