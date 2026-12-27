package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"strings"
	"testing"
)

func TestRestart(t *testing.T) {
	const image = "ghcr.io/example/web:latest"
	digest := "sha256:" + strings.Repeat("a", 64)
	token := t.TempDir() + "/token"
	if err := os.WriteFile(token, []byte("one"), 0600); err != nil {
		t.Fatal(err)
	}
	for _, tc := range []struct {
		name, ref, policy, previous string
		status, patches             int
	}{
		{"new digest", image, "Always", "", 200, 1},
		{"duplicate", image, "Always", digest, 200, 0},
		{"pinned", "ghcr.io/example/web:1", "Always", "", 200, 0},
		{"different image", "ghcr.io/example/other:latest", "Always", "", 200, 0},
		{"cached", image, "IfNotPresent", "", 200, 0},
		{"concurrent edit", image, "Always", "", 409, 1},
	} {
		t.Run(tc.name, func(t *testing.T) {
			patches := 0
			srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				if r.Header.Get("Authorization") != "Bearer one" {
					t.Errorf("unexpected request %s", r.URL.Path)
				}
				switch r.Method {
				case "GET":
					if r.URL.Path != "/apis/apps/v1/deployments" {
						t.Errorf("bad listing path: %s", r.URL.Path)
					}
					_, _ = fmt.Fprintf(w, `{"items":[{"metadata":{"name":"demo","namespace":"apps","resourceVersion":"17"},"spec":{"template":{"metadata":{"annotations":{%q:%q}},"spec":{"containers":[{"image":%q,"imagePullPolicy":%q}]}}}}]}`, annotation, tc.previous, tc.ref, tc.policy)
				case "PATCH":
					if r.URL.Path != "/apis/apps/v1/namespaces/apps/deployments/demo" {
						t.Errorf("bad patch path: %s", r.URL.Path)
					}
					patches++
					var p deployment
					if err := json.NewDecoder(r.Body).Decode(&p); err != nil || p.Metadata.ResourceVersion != "17" || p.Spec.Template.Metadata.Annotations[annotation] != digest || r.Header.Get("Content-Type") != "application/merge-patch+json" {
						t.Errorf("unexpected patch %+v %v", p, err)
					}
					w.WriteHeader(tc.status)
				default:
					t.Errorf("unexpected method %s", r.Method)
				}
			}))
			defer srv.Close()
			k := endpoint{srv.Client(), srv.URL, token}
			body, _ := json.Marshal(map[string]string{"image": image, "digest": digest})
			err := k.handle(t.Context(), delivery{Data: body})
			if (err != nil) != (tc.status != 200) || patches != tc.patches {
				t.Fatalf("err=%v patches=%d", err, patches)
			}
		})
	}
}

func TestDiscovery(t *testing.T) {
	token := t.TempDir() + "/token"
	if err := os.WriteFile(token, []byte("token"), 0600); err != nil {
		t.Fatal(err)
	}
	patches := map[string]int{}
	pages := 0
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method == "PATCH" {
			patches[r.URL.Path]++
			return
		}
		pages++
		ns, next := "first", "page=2"
		if r.URL.Query().Get("continue") == next {
			ns, next = "second", ""
		}
		_, _ = fmt.Fprintf(w, `{"metadata":{"continue":%q},"items":[{"metadata":{"name":"demo","namespace":%q,"resourceVersion":"4"},"spec":{"template":{"spec":{"containers":[{"image":"other"},{"image":"ghcr.io/owner/site:latest","imagePullPolicy":"Always"}]}}}}]}`, next, ns)
	}))
	defer srv.Close()
	k := endpoint{srv.Client(), srv.URL, token}
	for _, ref := range []string{"ghcr.io/owner/site:amd64", "docker.io/owner/site:latest", "ghcr.io/owner/site:latest"} {
		body, _ := json.Marshal(map[string]string{"image": ref, "digest": "sha256:" + strings.Repeat("b", 64)})
		if err := k.handle(t.Context(), delivery{Data: body}); err != nil {
			t.Fatal(err)
		}
	}
	if pages != 2 || patches["/apis/apps/v1/namespaces/first/deployments/demo"] != 1 || patches["/apis/apps/v1/namespaces/second/deployments/demo"] != 1 {
		t.Fatalf("pages=%d, patches=%v", pages, patches)
	}
}

func TestSettlement(t *testing.T) {
	token := t.TempDir() + "/token"
	if err := os.WriteFile(token, []byte("only-bus"), 0600); err != nil {
		t.Fatal(err)
	}
	for _, verb := range []string{"ack", "nack"} {
		t.Run(verb, func(t *testing.T) {
			settled := false
			srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				if r.Header.Get("Authorization") != "Bearer only-bus" || r.Method != "POST" {
					t.Error("bad auth or method")
				}
				if r.URL.Path == "/pull" {
					_, _ = fmt.Fprint(w, `{"deliveries":[{"ack_id":"abc","data":{"image":"ghcr.io/demo/app:latest"}}]}`)
					return
				}
				var m struct {
					IDs []string `json:"ack_ids"`
				}
				if err := json.NewDecoder(r.Body).Decode(&m); err != nil || len(m.IDs) != 1 || m.IDs[0] != "abc" || r.URL.Path != "/"+verb {
					t.Errorf("bad settlement: %v %s", err, r.URL.Path)
				}
				settled = true
				w.WriteHeader(204)
			}))
			defer srv.Close()
			bus := endpoint{srv.Client(), srv.URL, token}
			err := bus.receive(t.Context(), func(_ context.Context, d delivery) error {
				if verb == "nack" {
					return errors.New("conflict")
				}
				return nil
			})
			if err != nil || !settled {
				t.Fatalf("settlement: %v %v", err, settled)
			}
		})
	}
}

func TestPodImages(t *testing.T) {
	const image = "ghcr.io/owner/tool:latest"
	for _, tc := range []struct {
		name, spec string
		want       bool
	}{
		{"volume", `{"volumes":[{"name":"work","emptyDir":{}},{"name":"tool","image":{"reference":"ghcr.io/owner/tool:latest","pullPolicy":"Always"}}]}`, true},
		{"pinned volume", `{"volumes":[{"image":{"reference":"ghcr.io/owner/tool:1","pullPolicy":"Always"}}]}`, false},
		{"cached volume", `{"volumes":[{"image":{"reference":"ghcr.io/owner/tool:latest","pullPolicy":"IfNotPresent"}}]}`, false},
		{"unrelated volume", `{"volumes":[{"image":{"reference":"ghcr.io/owner/other:latest","pullPolicy":"Always"}}]}`, false},
		{"init", `{"initContainers":[{"image":"ghcr.io/owner/tool:latest","imagePullPolicy":"Always"}]}`, true},
		{"cached init", `{"initContainers":[{"image":"ghcr.io/owner/tool:latest","imagePullPolicy":"IfNotPresent"}]}`, false},
		{"missing pull policy", `{"volumes":[{"image":{"reference":"ghcr.io/owner/tool:latest"}}]}`, false},
	} {
		t.Run(tc.name, func(t *testing.T) {
			var d deployment
			if err := json.Unmarshal([]byte(tc.spec), &d.Spec.Template.Spec); err != nil {
				t.Fatal(err)
			}
			if got := d.follows(image); got != tc.want {
				t.Errorf("follows = %v, want %v", got, tc.want)
			}
		})
	}
}
