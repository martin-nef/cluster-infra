// Command agent-instructions renders an agent's instruction files from the
// platform's shared layers and the agent's own, and keeps them up to date as
// the mounted ConfigMaps change. See README.md.
package main

import (
	"flag"
	"fmt"
	"log"
	"os"
	"time"
)

var version = "dev"

const usage = `usage:
  agent-instructions [-watch INTERVAL] RUNTIME PLATFORM LOCAL OUT
  agent-instructions ready OUT

RUNTIME is claude or codex. PLATFORM holds developer.md, RUNTIME.md and AGENTS.md.
LOCAL holds optional agent instructions and other config files. OUT gets
the result. With -watch it renders again every INTERVAL and rewrites only
what changed. "ready" exits 0 once OUT has been rendered (a startup probe).
`

func main() {
	log.SetFlags(0)
	watch := flag.Duration("watch", 0, "render again every `INTERVAL`; 0 renders once")
	flag.Usage = func() { fmt.Fprint(os.Stderr, usage) }
	flag.Parse()
	args := flag.Args()
	switch {
	case len(args) == 2 && args[0] == "ready":
		if err := ready(args[1]); err != nil {
			log.Fatal(err)
		}
	case len(args) == 4:
		run(args[0], args[1], args[2], args[3], *watch)
	default:
		flag.Usage()
		os.Exit(64)
	}
}

// run renders once, and fails if that fails, so a broken setup stops the pod
// from starting. Then, with watch, it keeps the last good files on an error.
func run(runtime, platform, local, out string, watch time.Duration) {
	log.Printf("agent-instructions %s: %s from %s and %s into %s", version, runtime, platform, local, out)
	if err := once(runtime, platform, local, out); err != nil {
		log.Fatal(err)
	}
	if watch <= 0 {
		return
	}
	for range time.Tick(watch) {
		if err := once(runtime, platform, local, out); err != nil {
			log.Printf("keeping the last good files: %v", err)
		}
	}
}

func once(runtime, platform, local, out string) error {
	files, err := render(runtime, platform, local)
	if err != nil {
		return err
	}
	changed, err := sync(out, files)
	for _, name := range changed {
		log.Printf("wrote %s", name)
	}
	return err
}
