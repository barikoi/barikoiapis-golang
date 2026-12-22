package client

import (
	"context"
	"errors"
	"net"
	"net/http"
	"net/http/httptest"
	"net/url"
	"strings"
	"testing"
)

// TestDoNilOut covers the out == nil branch of do, unreachable from the
// public API (every method passes a response type).
func TestDoNilOut(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusOK)
		_, _ = w.Write([]byte(`{"status":200}`))
	}))
	defer srv.Close()

	c, err := NewClient("k", WithAllowInsecure(), WithBaseURL(srv.URL))
	if err != nil {
		t.Fatalf("NewClient: %v", err)
	}
	if err := c.do(context.Background(), func(ctx context.Context) (*http.Response, error) {
		return http.Get(srv.URL)
	}, nil); err != nil {
		t.Fatalf("do(nil): %v", err)
	}
}

func TestWrapTransportErrorRedactsQuery(t *testing.T) {
	const safeURL = "https://example.test/endpoint"
	const fullURL = safeURL + "?api_key=fake-test-key&query=address"
	tests := []struct {
		name  string
		cause error
	}{
		{"transport", errors.New("connection closed")},
		{"timeout", &net.DNSError{Err: "timed out", IsTimeout: true}},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			original := &url.Error{Op: "Get", URL: fullURL, Err: tt.cause}
			got := wrapTransportError(context.Background(), original)
			if msg := got.Error(); !strings.Contains(msg, safeURL) || strings.Contains(msg, "?") {
				t.Fatalf("expected an error with only the URL path, got %q", msg)
			}
			if original.URL != fullURL {
				t.Fatal("the original error was mutated")
			}
			if tt.name == "timeout" {
				var timeout *TimeoutError
				if !errors.As(got, &timeout) {
					t.Fatalf("expected TimeoutError, got %T", got)
				}
			} else if !errors.Is(got, tt.cause) {
				t.Fatalf("underlying error was lost: %v", got)
			}
		})
	}
}
