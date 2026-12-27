package main

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"log"
	"net/http"
	"os"
	"strings"
)

const annotation = "image-rollout.nefcloud.top/digest"

type endpoint struct {
	http           *http.Client
	url, tokenFile string
}

type container struct{ Image, ImagePullPolicy string }

type deployment struct {
	Metadata struct{ Namespace, Name, ResourceVersion string }
	Spec     struct {
		Template struct {
			Metadata struct{ Annotations map[string]string }
			Spec     struct {
				Containers, InitContainers []container
				Volumes                    []struct {
					Image *struct{ Reference, PullPolicy string }
				}
			}
		}
	}
}

func (k endpoint) request(ctx context.Context, method, path string, body []byte, result any) error {
	token, err := os.ReadFile(k.tokenFile)
	if err != nil {
		return err
	}
	req, err := http.NewRequestWithContext(ctx, method, k.url+path, bytes.NewReader(body))
	if err != nil {
		return err
	}
	req.Header.Set("Authorization", "Bearer "+strings.TrimSpace(string(token)))
	if method == http.MethodPost {
		req.Header.Set("Content-Type", "application/json")
	} else if body != nil {
		req.Header.Set("Content-Type", "application/merge-patch+json")
	}
	resp, err := k.http.Do(req)
	if err != nil {
		return err
	}
	defer func() { _ = resp.Body.Close() }()
	if resp.StatusCode != http.StatusOK && resp.StatusCode != http.StatusNoContent {
		return fmt.Errorf("%s %s: %s", method, path, resp.Status)
	}
	if result != nil {
		return json.NewDecoder(resp.Body).Decode(result)
	}
	return nil
}

func (d *deployment) follows(image string) bool {
	spec := &d.Spec.Template.Spec
	for _, containers := range [][]container{spec.Containers, spec.InitContainers} {
		for _, c := range containers {
			if c.Image == image && c.ImagePullPolicy == "Always" {
				return true
			}
		}
	}
	for _, v := range spec.Volumes {
		if v.Image != nil && v.Image.Reference == image && v.Image.PullPolicy == "Always" {
			return true
		}
	}
	return false
}

// Only touch a Deployment while it still follows the configured tag.
// resourceVersion guards against a concurrent edit between LIST and PATCH.
func (k endpoint) restart(ctx context.Context, d deployment, image, digest string) error {
	ns, name := d.Metadata.Namespace, d.Metadata.Name
	path := "/apis/apps/v1/namespaces/" + ns + "/deployments/" + name
	if d.Spec.Template.Metadata.Annotations[annotation] == digest || !d.follows(image) {
		return nil
	}
	patch, err := json.Marshal(map[string]any{
		"metadata": map[string]string{"resourceVersion": d.Metadata.ResourceVersion},
		"spec": map[string]any{"template": map[string]any{"metadata": map[string]any{
			"annotations": map[string]string{annotation: digest},
		}}},
	})
	if err != nil {
		return err
	}
	if err := k.request(ctx, http.MethodPatch, path+"?fieldManager=flux-client-side-apply", patch, nil); err != nil {
		return err
	}
	log.Printf("restarted %q for %q %q", ns+"/"+name, image, digest)
	return nil
}
