// Command bundle packs the artifacts of many Lean modules into one library bundle:
//
//	bundle -out lib.leanbundle -parts parts.txt
//
// parts.txt has one `<module>\t<path>` line per artifact, each module's parts in `importArts`
// order (`.olean`, `.olean.server`, `.olean.private`, `.ir.sig`, `.ir`). The bundle starts with
// one line of JSON mapping each module to its parts as `offset+size`, in the shape of Lean's
// `ImportArtifacts`, followed by the parts, each aligned to a page so Lean can map it directly.
package main

import (
	"bufio"
	"encoding/json"
	"flag"
	"fmt"
	"io"
	"log"
	"os"
	"strings"
)

// Page size to align parts to: a multiple of every common page size (4 KiB on x86-64, 16 KiB on
// Apple silicon), as `mmap` offsets must be page-aligned.
const pageSize = 16384

type part struct {
	path string
	size int64
}

func main() {
	out := flag.String("out", "", "bundle to write")
	partsFile := flag.String("parts", "", "file listing `<module>\\t<path>` per part")
	flag.Parse()

	f, err := os.Open(*partsFile)
	if err != nil {
		log.Fatal(err)
	}
	var modules []string
	parts := map[string][2][]part{}
	scanner := bufio.NewScanner(f)
	scanner.Buffer(make([]byte, 1<<20), 1<<20)
	for scanner.Scan() {
		module, path, ok := strings.Cut(scanner.Text(), "\t")
		if !ok {
			log.Fatalf("malformed line %q", scanner.Text())
		}
		info, err := os.Stat(path)
		if err != nil {
			log.Fatal(err)
		}
		groups, seen := parts[module]
		if !seen {
			modules = append(modules, module)
		}
		// Group 0: `.olean` parts; group 1: IR parts.
		group := 0
		if strings.HasSuffix(path, ".ir") || strings.HasSuffix(path, ".ir.sig") {
			group = 1
		}
		groups[group] = append(groups[group], part{path, info.Size()})
		parts[module] = groups
	}
	if err := scanner.Err(); err != nil {
		log.Fatal(err)
	}

	// The index's length depends on the offsets it contains, which depend on where the data
	// starts; iterate until the data start no longer moves.
	align := func(n int64) int64 { return (n + pageSize - 1) / pageSize * pageSize }
	var index []byte
	dataStart := int64(pageSize)
	for {
		offset := dataStart
		entries := map[string][][]string{}
		for _, module := range modules {
			groups := parts[module]
			entry := [][]string{{}, {}}
			for g := 0; g < 2; g++ {
				for _, p := range groups[g] {
					entry[g] = append(entry[g], fmt.Sprintf("%d+%d", offset, p.size))
					offset = align(offset + p.size)
				}
			}
			if len(entry[1]) == 0 {
				entry = entry[:1]
			}
			entries[module] = entry
		}
		index, err = json.Marshal(entries)
		if err != nil {
			log.Fatal(err)
		}
		if needed := align(int64(len(index)) + 1); needed != dataStart {
			dataStart = needed
			continue
		}
		break
	}

	w, err := os.Create(*out)
	if err != nil {
		log.Fatal(err)
	}
	buf := bufio.NewWriterSize(w, 1<<20)
	written := int64(0)
	pad := func(to int64) {
		if _, err := buf.Write(make([]byte, to-written)); err != nil {
			log.Fatal(err)
		}
		written = to
	}
	if _, err := buf.Write(append(index, '\n')); err != nil {
		log.Fatal(err)
	}
	written = int64(len(index)) + 1
	pad(dataStart)
	for _, module := range modules {
		groups := parts[module]
		for g := 0; g < 2; g++ {
			for _, p := range groups[g] {
				in, err := os.Open(p.path)
				if err != nil {
					log.Fatal(err)
				}
				n, err := io.Copy(buf, in)
				in.Close()
				if err != nil {
					log.Fatal(err)
				}
				written += n
				pad(align(written))
			}
		}
	}
	if err := buf.Flush(); err != nil {
		log.Fatal(err)
	}
	if err := w.Close(); err != nil {
		log.Fatal(err)
	}
}
