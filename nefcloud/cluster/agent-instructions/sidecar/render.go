package main

import (
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"regexp"
	"strings"
)

// The two layers. Each comes from the platform directory (required) and the
// agent's own directory (optional), in that order.
const (
	developerFile = "developer.md" // the rules and the user's preferences
	guideFile     = "AGENTS.md"    // the guide
	readyFile     = ".rendered"    // written after the first sync
)

var developerKey = regexp.MustCompile(`(?m)^\s*developer_instructions\s*=`)

// render returns the files to write for runtime: every other regular file of
// the local directory as it is, plus
//
//	claude: CLAUDE.md, both layers in one file (the managed CLAUDE.md)
//	codex:  config.toml with developer_instructions set to the rules, and
//	        AGENTS.md with the guide
func render(runtime, platform, local string) (map[string][]byte, error) {
	if runtime != "claude" && runtime != "codex" {
		return nil, fmt.Errorf("unknown runtime %q: want claude or codex", runtime)
	}
	developer, err := layer(developerFile, platform, local, runtime+".md")
	if err != nil {
		return nil, err
	}
	guide, err := layer(guideFile, platform, local)
	if err != nil {
		return nil, err
	}
	files, err := others(local)
	if err != nil {
		return nil, err
	}
	switch runtime {
	case "claude":
		files["CLAUDE.md"] = []byte(developer + "\n" + guide)
	case "codex":
		config := files["config.toml"]
		if developerKey.Match(config) {
			return nil, errors.New("config.toml sets developer_instructions itself: put them in developer.md")
		}
		files["config.toml"] = append([]byte("developer_instructions = "+tomlString(developer)+"\n"), config...)
		files["AGENTS.md"] = []byte(guide)
	}
	return files, nil
}

// layer joins the required platform files, then the agent's own file if present.
func layer(name, platform, local string, extra ...string) (string, error) {
	var parts []string
	for _, file := range append([]string{name}, extra...) {
		shared, err := os.ReadFile(filepath.Join(platform, file))
		if err != nil {
			return "", err
		}
		parts = append(parts, strings.TrimSpace(string(shared)))
	}
	own, err := os.ReadFile(filepath.Join(local, name))
	switch {
	case err == nil:
		parts = append(parts, strings.TrimSpace(string(own)))
	case !errors.Is(err, fs.ErrNotExist):
		return "", err
	}
	return strings.Join(parts, "\n\n") + "\n", nil
}

// others reads the local directory's regular files except the two layers. It
// skips dot names, which hides a ConfigMap volume's ..data and timestamped
// directory, and follows the symlinks to its files.
func others(dir string) (map[string][]byte, error) {
	files := map[string][]byte{}
	entries, err := os.ReadDir(dir)
	if errors.Is(err, fs.ErrNotExist) {
		return files, nil
	}
	if err != nil {
		return nil, err
	}
	for _, e := range entries {
		name := e.Name()
		if strings.HasPrefix(name, ".") || name == developerFile || name == guideFile {
			continue
		}
		path := filepath.Join(dir, name)
		info, err := os.Stat(path)
		if err != nil {
			return nil, err
		}
		if !info.Mode().IsRegular() {
			continue
		}
		if files[name], err = os.ReadFile(path); err != nil {
			return nil, err
		}
	}
	return files, nil
}

// tomlString quotes s as a TOML basic string. JSON's escapes are valid TOML;
// DEL is the one control character JSON leaves as it is.
func tomlString(s string) string {
	var b bytes.Buffer
	enc := json.NewEncoder(&b)
	enc.SetEscapeHTML(false)
	_ = enc.Encode(s) // a string always encodes
	return strings.ReplaceAll(strings.TrimSuffix(b.String(), "\n"), "\x7f", `\u007f`)
}

// sync writes the files that differ from what out holds, each by a rename, so
// a reader never sees half a file. It returns the names it wrote, and marks
// out ready once all files are there.
func sync(out string, files map[string][]byte) ([]string, error) {
	var changed []string
	for name, body := range files {
		path := filepath.Join(out, name)
		if old, err := os.ReadFile(path); err == nil && bytes.Equal(old, body) {
			continue
		}
		if err := replace(out, path, body); err != nil {
			return changed, err
		}
		changed = append(changed, name)
	}
	if err := replace(out, filepath.Join(out, readyFile), nil); err != nil {
		return changed, err
	}
	return changed, nil
}

func replace(dir, path string, body []byte) error {
	tmp, err := os.CreateTemp(dir, ".tmp-*")
	if err != nil {
		return err
	}
	defer func() { _ = os.Remove(tmp.Name()) }() // fails harmlessly after the rename
	if _, err := tmp.Write(body); err != nil {
		_ = tmp.Close()
		return err
	}
	if err := tmp.Chmod(0o444); err != nil {
		_ = tmp.Close()
		return err
	}
	if err := tmp.Close(); err != nil {
		return err
	}
	return os.Rename(tmp.Name(), path)
}

// ready says whether out has been synced once: the sidecar's startup probe.
func ready(out string) error {
	_, err := os.Stat(filepath.Join(out, readyFile))
	return err
}
