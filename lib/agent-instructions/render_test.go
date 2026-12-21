package main

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func write(t *testing.T, dir, name, body string) {
	t.Helper()
	if err := os.MkdirAll(dir, 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(dir, name), []byte(body), 0o644); err != nil {
		t.Fatal(err)
	}
}

func dirs(t *testing.T) (platform, local, out string) {
	t.Helper()
	root := t.TempDir()
	platform, local, out = filepath.Join(root, "platform"), filepath.Join(root, "local"), filepath.Join(root, "out")
	write(t, platform, "developer.md", "Shared rules.\n")
	write(t, platform, "claude.md", "Claude rules.\n")
	write(t, platform, "codex.md", "Codex rules.\n")
	write(t, platform, "AGENTS.md", "\nShared guide.\n\n")
	if err := os.MkdirAll(out, 0o755); err != nil {
		t.Fatal(err)
	}
	return platform, local, out
}

func TestClaudeCombinesBothLayersAndCopiesOtherFiles(t *testing.T) {
	platform, local, _ := dirs(t)
	write(t, local, "developer.md", "Own rules.")
	write(t, local, "AGENTS.md", "Own guide.")
	write(t, local, "managed-settings.json", `{"a":1}`)
	files, err := render("claude", platform, local)
	if err != nil {
		t.Fatal(err)
	}
	want := "Shared rules.\n\nClaude rules.\n\nOwn rules.\n\nShared guide.\n\nOwn guide.\n"
	if got := string(files["CLAUDE.md"]); got != want {
		t.Errorf("CLAUDE.md = %q, want %q", got, want)
	}
	if got := string(files["managed-settings.json"]); got != `{"a":1}` {
		t.Errorf("managed-settings.json = %q", got)
	}
	if len(files) != 2 {
		t.Errorf("files = %v, want CLAUDE.md and managed-settings.json", keys(files))
	}
}

func TestLocalLayersAreOptional(t *testing.T) {
	platform, local, _ := dirs(t)
	files, err := render("claude", platform, local)
	if err != nil {
		t.Fatal(err)
	}
	if got, want := string(files["CLAUDE.md"]), "Shared rules.\n\nClaude rules.\n\nShared guide.\n"; got != want {
		t.Errorf("CLAUDE.md = %q, want %q", got, want)
	}
}

func TestPlatformLayersAreRequired(t *testing.T) {
	platform, local, _ := dirs(t)
	if err := os.Remove(filepath.Join(platform, "AGENTS.md")); err != nil {
		t.Fatal(err)
	}
	if _, err := render("claude", platform, local); err == nil {
		t.Fatal("render without the platform AGENTS.md: want an error")
	}
}

func TestCodexPutsDeveloperInstructionsFirstInConfig(t *testing.T) {
	platform, local, _ := dirs(t)
	write(t, local, "developer.md", "Say \"hi\"\tthen\\stop.\x7f")
	write(t, local, "config.toml", "approval_policy = \"never\"\n\n[otel]\nx = 1\n")
	files, err := render("codex", platform, local)
	if err != nil {
		t.Fatal(err)
	}
	want := `developer_instructions = "Shared rules.\n\nCodex rules.\n\nSay \"hi\"\tthen\\stop.\u007f\n"` + "\n" +
		"approval_policy = \"never\"\n\n[otel]\nx = 1\n"
	if got := string(files["config.toml"]); got != want {
		t.Errorf("config.toml =\n%s\nwant\n%s", got, want)
	}
	if got, want := string(files["AGENTS.md"]), "Shared guide.\n"; got != want {
		t.Errorf("AGENTS.md = %q, want %q", got, want)
	}
}

func TestCodexRefusesASecondDeveloperInstructions(t *testing.T) {
	platform, local, _ := dirs(t)
	write(t, local, "config.toml", "developer_instructions = \"x\"\n")
	if _, err := render("codex", platform, local); err == nil {
		t.Fatal("want an error: config.toml already sets developer_instructions")
	}
}

func TestUnknownRuntime(t *testing.T) {
	platform, local, _ := dirs(t)
	if _, err := render("gpt", platform, local); err == nil {
		t.Fatal("want an error for an unknown runtime")
	}
}

// A ConfigMap volume holds ..data and a timestamped directory next to symlinks
// to the files: only the files count.
func TestSkipsConfigMapInternals(t *testing.T) {
	platform, local, _ := dirs(t)
	stamp := filepath.Join(local, "..2026_12_21")
	write(t, stamp, "config.toml", "x = 1\n")
	if err := os.Symlink("..2026_12_21", filepath.Join(local, "..data")); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(filepath.Join("..data", "config.toml"), filepath.Join(local, "config.toml")); err != nil {
		t.Fatal(err)
	}
	files, err := render("codex", platform, local)
	if err != nil {
		t.Fatal(err)
	}
	if len(files) != 2 || !strings.HasSuffix(string(files["config.toml"]), "x = 1\n") {
		t.Errorf("files = %v, config.toml = %q", keys(files), files["config.toml"])
	}
}

func TestSyncWritesOnlyChangesAndMarksReady(t *testing.T) {
	_, _, out := dirs(t)
	if err := ready(out); err == nil {
		t.Fatal("ready before the first sync: want an error")
	}
	changed, err := sync(out, map[string][]byte{"a": []byte("1"), "b": []byte("2")})
	if err != nil || len(changed) != 2 {
		t.Fatalf("first sync: changed %v, err %v", changed, err)
	}
	if err := ready(out); err != nil {
		t.Fatalf("ready after the first sync: %v", err)
	}
	old, _ := os.Stat(filepath.Join(out, "a"))
	time.Sleep(10 * time.Millisecond)
	changed, err = sync(out, map[string][]byte{"a": []byte("1"), "b": []byte("3")})
	if err != nil || len(changed) != 1 || changed[0] != "b" {
		t.Fatalf("second sync: changed %v, err %v, want [b]", changed, err)
	}
	now, _ := os.Stat(filepath.Join(out, "a"))
	if !os.SameFile(old, now) {
		t.Error("sync rewrote a file that did not change")
	}
	if b, _ := os.ReadFile(filepath.Join(out, "b")); string(b) != "3" {
		t.Errorf("b = %q, want 3", b)
	}
	leftovers, _ := filepath.Glob(filepath.Join(out, ".tmp-*"))
	if len(leftovers) != 0 {
		t.Errorf("temporary files left: %v", leftovers)
	}
}

func keys(m map[string][]byte) []string {
	var k []string
	for name := range m {
		k = append(k, name)
	}
	return k
}

func TestOnlySelectedRuntimeRulesAreRequired(t *testing.T) {
	platform, local, _ := dirs(t)
	if err := os.Remove(filepath.Join(platform, "codex.md")); err != nil {
		t.Fatal(err)
	}
	if _, err := render("codex", platform, local); err == nil {
		t.Fatal("render without codex.md succeeded")
	}
	if _, err := render("claude", platform, local); err != nil {
		t.Fatal(err)
	}
}
