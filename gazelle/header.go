package lean

import (
	"strings"
	"unicode"
	"unicode/utf8"
)

// Import is one `[public] [meta] import [all] M` line of a Lean module header.
type Import struct {
	Module string
	Public bool
	Meta   bool
	All    bool
}

// Header is the part of a Lean file that determines its imports.
type Header struct {
	// IsModule reports whether the file starts with `module` (the module system).
	IsModule bool
	// Prelude reports whether the file starts with `prelude`, which suppresses the implicit
	// `import Init`.
	Prelude bool
	Imports []Import
}

// ParseHeader reads the header of a Lean file: an optional `module`, an optional `prelude`, then
// any number of imports. Parsing stops at the first token that cannot continue the header, so
// the rest of the file is never examined.
func ParseHeader(src string) Header {
	t := tokenizer{src: src}
	var h Header
	if t.peek(0) == "module" {
		t.next()
		h.IsModule = true
	}
	if t.peek(0) == "prelude" {
		t.next()
		h.Prelude = true
	}
	for {
		// `public` and `meta` also start ordinary commands (`public section`, `meta def`), so only
		// consume them when an `import` follows.
		var imp Import
		i := 0
		if t.peek(i) == "public" {
			imp.Public = true
			i++
		}
		if t.peek(i) == "meta" {
			imp.Meta = true
			i++
		}
		if t.peek(i) != "import" {
			return h
		}
		for ; i >= 0; i-- {
			t.next()
		}
		if t.peek(0) == "all" {
			t.next()
			imp.All = true
		}
		name := t.next()
		if name == "" {
			return h
		}
		imp.Module = unescapeName(name)
		// Outside the module system every import is exported (`HeaderSyntax.imports` in
		// src/Lean/Elab/Import.lean: `isExported := publicTk.isSome || moduleTk.isNone`).
		imp.Public = imp.Public || !h.IsModule
		h.Imports = append(h.Imports, imp)
	}
}

// unescapeName removes Lean's «» name quoting, e.g. `«Foo».Bar` -> `Foo.Bar`.
func unescapeName(name string) string {
	return strings.NewReplacer("«", "", "»", "").Replace(name)
}

type tokenizer struct {
	src    string
	pos    int
	tokens []string
}

// peek returns the token i positions ahead without consuming it, or "" at the end of input.
func (t *tokenizer) peek(i int) string {
	for len(t.tokens) <= i {
		tok := t.scan()
		if tok == "" {
			return ""
		}
		t.tokens = append(t.tokens, tok)
	}
	return t.tokens[i]
}

func (t *tokenizer) next() string {
	tok := t.peek(0)
	if len(t.tokens) > 0 {
		t.tokens = t.tokens[1:]
	}
	return tok
}

// scan returns the next whitespace-separated token, skipping `--` line comments and (nested)
// `/- -/` block comments, including doc comments.
func (t *tokenizer) scan() string {
	for t.pos < len(t.src) {
		switch {
		case strings.HasPrefix(t.src[t.pos:], "--"):
			end := strings.IndexByte(t.src[t.pos:], '\n')
			if end < 0 {
				t.pos = len(t.src)
			} else {
				t.pos += end + 1
			}
		case strings.HasPrefix(t.src[t.pos:], "/-"):
			t.skipBlockComment()
		default:
			r, size := utf8.DecodeRuneInString(t.src[t.pos:])
			if unicode.IsSpace(r) {
				t.pos += size
				continue
			}
			return t.scanWord()
		}
	}
	return ""
}

func (t *tokenizer) skipBlockComment() {
	depth := 0
	for t.pos < len(t.src) {
		switch {
		case strings.HasPrefix(t.src[t.pos:], "/-"):
			depth++
			t.pos += 2
		case strings.HasPrefix(t.src[t.pos:], "-/"):
			depth--
			t.pos += 2
			if depth == 0 {
				return
			}
		default:
			t.pos++
		}
	}
}

func (t *tokenizer) scanWord() string {
	start := t.pos
	quoted := false
	for t.pos < len(t.src) {
		r, size := utf8.DecodeRuneInString(t.src[t.pos:])
		switch {
		case r == '«':
			quoted = true
		case r == '»':
			quoted = false
		case !quoted && (unicode.IsSpace(r) || strings.HasPrefix(t.src[t.pos:], "--") || strings.HasPrefix(t.src[t.pos:], "/-")):
			return t.src[start:t.pos]
		}
		t.pos += size
	}
	return t.src[start:t.pos]
}
