// Command image-rollout restarts opted-in Deployments on GHCR tag changes.
package main

import (
	"context"
	"crypto/tls"
	"crypto/x509"
	"encoding/json"
	"errors"
	"log"
	"net/http"
	"net/url"
	"os"
	"os/signal"
	"strings"
	"syscall"
	"time"
)

func main() {
	const sa = "/var/run/secrets/kubernetes.io/serviceaccount/"
	pem, err := os.ReadFile(sa + "ca.crt")
	if err != nil {
		log.Fatal(err)
	}
	roots := x509.NewCertPool()
	if !roots.AppendCertsFromPEM(pem) {
		log.Fatal("invalid API CA")
	}
	httpClient := &http.Client{
		Timeout:       10 * time.Second,
		Transport:     &http.Transport{TLSClientConfig: &tls.Config{RootCAs: roots, MinVersion: tls.VersionTLS12}},
		CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse },
	}
	k := endpoint{httpClient, "https://kubernetes.default.svc", sa + "token"}
	ctx, cancel := signal.NotifyContext(context.Background(), syscall.SIGTERM, os.Interrupt)
	defer cancel()
	const subscription = "http://gateway.event-bus.svc/v1/topics/ghcr-images/subscriptions/image-rollout"
	bus := endpoint{&http.Client{Timeout: 40 * time.Second, CheckRedirect: httpClient.CheckRedirect}, subscription, "/var/run/secrets/event-bus/token"}
	for ctx.Err() == nil {
		if err := bus.receive(ctx, k.handle); err != nil && ctx.Err() == nil {
			log.Printf("subscription: %v", err)
			select {
			case <-ctx.Done():
				return
			case <-time.After(5 * time.Second):
			}
		}
	}
}

// Discover targets from Kubernetes. The webhook never supplies a Deployment
// name or API path. Retry the whole delivery if any target failed.
func (k endpoint) handle(ctx context.Context, d delivery) error {
	var msg struct{ Image, Digest string }
	if err := json.Unmarshal(d.Data, &msg); err != nil {
		return err
	}
	if !strings.HasPrefix(msg.Image, "ghcr.io/") || !strings.HasSuffix(msg.Image, ":latest") || msg.Digest == "" {
		return nil
	}
	var failures []error
	var cursor string
	for {
		var page struct {
			Metadata struct{ Continue string }
			Items    []deployment
		}
		path := "/apis/apps/v1/deployments?limit=100&continue=" + url.QueryEscape(cursor)
		if err := k.request(ctx, http.MethodGet, path, nil, &page); err != nil {
			return err
		}
		for _, item := range page.Items {
			if err := k.restart(ctx, item, msg.Image, msg.Digest); err != nil {
				failures = append(failures, err)
			}
		}
		cursor = page.Metadata.Continue
		if cursor == "" {
			return errors.Join(failures...)
		}
	}
}

type delivery struct {
	ID   string `json:"ack_id"`
	Data json.RawMessage
}

// Long-poll one event at a time. Work must stop before the lease expires.
// On a failed settlement the bus redelivers and the digest check is safe.
func (bus endpoint) receive(ctx context.Context, handle func(context.Context, delivery) error) error {
	var batch struct{ Deliveries []delivery }
	pull := []byte(`{"max_messages":1,"wait_seconds":30,"ack_deadline_seconds":120}`)
	if err := bus.request(ctx, http.MethodPost, "/pull", pull, &batch); err != nil {
		return err
	}
	if len(batch.Deliveries) == 0 {
		return nil
	}
	d := batch.Deliveries[0]
	work, cancel := context.WithTimeout(ctx, 90*time.Second)
	defer cancel()
	verb := "/ack"
	if err := handle(work, d); err != nil {
		log.Printf("retrying event: %v", err)
		verb = "/nack"
	}
	body, err := json.Marshal(map[string][]string{"ack_ids": {d.ID}})
	if err != nil {
		return err
	}
	return bus.request(ctx, http.MethodPost, verb, body, nil)
}
