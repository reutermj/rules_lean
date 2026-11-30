// Package lean is a Gazelle extension that generates `lean_module` targets from Lean sources.
//
// Every `.lean` file becomes one `lean_module` named after the file. Its module name is the file's
// path relative to the nearest `# gazelle:lean_module_root` directory. Each import is listed in
// the attribute for its keywords: `deps` (`import`), `public_deps`, `meta_deps` and `all_deps`;
// `public meta import M` lists `M` in both `public_deps` and `meta_deps`.
package lean

import (
	"flag"
	"log"
	"os"
	"path"
	"path/filepath"
	"sort"
	"strings"

	"github.com/bazelbuild/bazel-gazelle/config"
	"github.com/bazelbuild/bazel-gazelle/label"
	"github.com/bazelbuild/bazel-gazelle/language"
	"github.com/bazelbuild/bazel-gazelle/repo"
	"github.com/bazelbuild/bazel-gazelle/resolve"
	"github.com/bazelbuild/bazel-gazelle/rule"
)

const (
	languageName = "lean"
	moduleKind   = "lean_module"

	// Marks the directory that module names are relative to. Without a value, the directory of
	// the BUILD file holding the directive.
	moduleRootDirective = "lean_module_root"
	// Overrides the package that holds the standard library, e.g. `@rules_lean//lean/stdlib`.
	// `off` resolves `Init`, `Std` and `Lean` like any other module, for building Lean itself.
	stdlibDirective = "lean_stdlib"
	// Overrides the visibility of generated modules (space-separated labels). Default: the
	// module root and its subpackages.
	visibilityDirective = "lean_visibility"
)

// Import flag -> the `lean_module` attribute listing imports with that flag.
var flagAttrs = map[string]string{"public": "public_deps", "meta": "meta_deps", "all": "all_deps"}

// Root module names whose imports resolve to the standard library shipped with the toolchain.
var stdlibRoots = map[string]bool{"Init": true, "Std": true, "Lean": true}

type leanConfig struct {
	// Repository-relative directory that module names are relative to.
	moduleRoot string
	// Package of the standard library targets, or "" to resolve standard library imports
	// through the index.
	stdlib string
	// Visibility of generated modules; nil means the module root's subpackages.
	visibility []string
}

type leanLang struct{}

// NewLanguage is called by `gazelle_binary`.
func NewLanguage() language.Language { return &leanLang{} }

func (*leanLang) Name() string { return languageName }

func (*leanLang) RegisterFlags(*flag.FlagSet, string, *config.Config) {}

func (*leanLang) CheckFlags(*flag.FlagSet, *config.Config) error { return nil }

func (*leanLang) KnownDirectives() []string {
	return []string{moduleRootDirective, stdlibDirective, visibilityDirective}
}

func getConfig(c *config.Config) *leanConfig {
	if lc, ok := c.Exts[languageName].(*leanConfig); ok {
		return lc
	}
	return &leanConfig{stdlib: defaultStdlib(c)}
}

// defaultStdlib names the standard library as seen from the repository being generated: the
// main repository of rules_lean itself, or a project depending on it.
func defaultStdlib(c *config.Config) string {
	if c.ModuleToApparentName != nil {
		if name := c.ModuleToApparentName("rules_lean"); name != "" {
			return "@" + name + "//lean/stdlib"
		}
	}
	return "//lean/stdlib"
}

func (*leanLang) Configure(c *config.Config, rel string, f *rule.File) {
	lc := *getConfig(c)
	if f != nil {
		for _, d := range f.Directives {
			switch d.Key {
			case moduleRootDirective:
				lc.moduleRoot = path.Join(rel, d.Value)
			case stdlibDirective:
				if d.Value == "off" {
					lc.stdlib = ""
				} else {
					lc.stdlib = d.Value
				}
			case visibilityDirective:
				lc.visibility = strings.Fields(d.Value)
			}
		}
	}
	c.Exts[languageName] = &lc
}

func (*leanLang) Kinds() map[string]rule.KindInfo {
	return map[string]rule.KindInfo{
		moduleKind: {
			NonEmptyAttrs:  map[string]bool{"src": true},
			MergeableAttrs: map[string]bool{"is_module": true, "module": true, "src": true},
			ResolveAttrs: map[string]bool{
				"all_deps":    true,
				"deps":        true,
				"meta_deps":   true,
				"public_deps": true,
			},
		},
	}
}

func (*leanLang) Loads() []rule.LoadInfo {
	panic("ApparentLoads should be called instead")
}

func (*leanLang) ApparentLoads(moduleToApparentName func(string) string) []rule.LoadInfo {
	defs := "//lean:defs.bzl"
	if name := moduleToApparentName("rules_lean"); name != "" {
		defs = "@" + name + defs
	}
	return []rule.LoadInfo{{Name: defs, Symbols: []string{moduleKind}}}
}

func (*leanLang) Fix(*config.Config, *rule.File) {}

// moduleName returns the Lean module name of the file `base` in directory `rel`.
func moduleName(lc *leanConfig, rel, base string) string {
	dir := rel
	if lc.moduleRoot != "" {
		dir = strings.TrimPrefix(strings.TrimPrefix(rel, lc.moduleRoot), "/")
	}
	name := strings.TrimSuffix(base, ".lean")
	if dir == "" {
		return name
	}
	return strings.ReplaceAll(dir, "/", ".") + "." + name
}

func (*leanLang) GenerateRules(args language.GenerateArgs) language.GenerateResult {
	lc := getConfig(args.Config)
	var res language.GenerateResult
	sources := map[string]bool{}
	for _, f := range args.RegularFiles {
		if filepath.Ext(f) != ".lean" {
			continue
		}
		sources[f] = true
		content, err := os.ReadFile(filepath.Join(args.Dir, f))
		if err != nil {
			log.Printf("%s: %v", filepath.Join(args.Rel, f), err)
			continue
		}
		r := rule.NewRule(moduleKind, strings.TrimSuffix(f, ".lean"))
		r.SetAttr("src", f)
		r.SetAttr("module", moduleName(lc, args.Rel, f))
		header := ParseHeader(string(content))
		if header.IsModule {
			r.DelAttr("is_module")
		} else {
			r.SetAttr("is_module", false)
		}
		visibility := lc.visibility
		if visibility == nil {
			visibility = []string{"//" + lc.moduleRoot + ":__subpackages__"}
		}
		r.SetAttr("visibility", visibility)
		res.Gen = append(res.Gen, r)
		res.Imports = append(res.Imports, importsOf(header))
	}
	// Remove modules whose source file is gone.
	if args.File != nil {
		for _, r := range args.File.Rules {
			if r.Kind() == moduleKind && !sources[r.AttrString("src")] {
				res.Empty = append(res.Empty, rule.NewRule(moduleKind, r.Name()))
			}
		}
	}
	return res
}

// importsOf returns a file's imports as module name -> kind, merging repeated imports of the same
// module, which then need everything each import needs.
func importsOf(h Header) map[string]string {
	imports := h.Imports
	if !h.Prelude {
		// Without `prelude`, Lean adds `import Init` and `meta import Init`, both exported by
		// default (`HeaderSyntax.imports` in src/Lean/Elab/Import.lean).
		imports = append([]Import{{Module: "Init", Public: true}, {Module: "Init", Public: true, Meta: true}}, imports...)
	}
	flags := map[string]*Import{}
	for _, imp := range imports {
		merged, ok := flags[imp.Module]
		if !ok {
			merged = &Import{Module: imp.Module}
			flags[imp.Module] = merged
		}
		merged.Public = merged.Public || imp.Public
		merged.Meta = merged.Meta || imp.Meta
		merged.All = merged.All || imp.All
	}
	kinds := map[string]string{}
	for mod, imp := range flags {
		var kind []string
		if imp.Public {
			kind = append(kind, "public")
		}
		if imp.Meta {
			kind = append(kind, "meta")
		}
		if imp.All {
			kind = append(kind, "all")
		}
		kinds[mod] = strings.Join(kind, " ")
	}
	return kinds
}

func (*leanLang) Imports(_ *config.Config, r *rule.Rule, _ *rule.File) []resolve.ImportSpec {
	if module := r.AttrString("module"); module != "" {
		return []resolve.ImportSpec{{Lang: languageName, Imp: module}}
	}
	return nil
}

func (*leanLang) Embeds(*rule.Rule, label.Label) []label.Label { return nil }

func (*leanLang) Resolve(c *config.Config, ix *resolve.RuleIndex, _ *repo.RemoteCache, r *rule.Rule, imports interface{}, from label.Label) {
	lc := getConfig(c)
	lists := map[string][]string{}
	modules := make([]string, 0)
	for module := range imports.(map[string]string) {
		modules = append(modules, module)
	}
	sort.Strings(modules)
	for _, module := range modules {
		var dep string
		if root, _, _ := strings.Cut(module, "."); stdlibRoots[root] && lc.stdlib != "" {
			dep = lc.stdlib + ":" + module
		} else {
			results := ix.FindRulesByImportWithConfig(c, resolve.ImportSpec{Lang: languageName, Imp: module}, languageName)
			if len(results) == 0 {
				log.Printf("%s: cannot resolve import %s", from, module)
				continue
			}
			if results[0].Label.Equal(from) {
				continue
			}
			dep = results[0].Label.Rel(from.Repo, from.Pkg).String()
		}
		kind := imports.(map[string]string)[module]
		if kind == "" {
			lists["deps"] = append(lists["deps"], dep)
		}
		for _, flag := range strings.Fields(kind) {
			lists[flagAttrs[flag]] = append(lists[flagAttrs[flag]], dep)
		}
	}
	for _, attr := range []string{"deps", "public_deps", "meta_deps", "all_deps"} {
		if len(lists[attr]) == 0 {
			r.DelAttr(attr)
			continue
		}
		sort.SliceStable(lists[attr], func(i, j int) bool {
			return labelSortKey(lists[attr][i]) < labelSortKey(lists[attr][j])
		})
		r.SetAttr(attr, lists[attr])
	}
}

// labelSortKey orders labels like buildifier sorts `deps`: same-package labels, then labels in
// the same repository, then labels in other repositories.
func labelSortKey(l string) string {
	switch {
	case strings.HasPrefix(l, ":"):
		return "0" + l
	case strings.HasPrefix(l, "//"):
		return "1" + l
	default:
		return "2" + l
	}
}
