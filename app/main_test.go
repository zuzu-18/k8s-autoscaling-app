package main

import (
	"net/http/httptest"
	"strings"
	"testing"
)

func get(s *server, path string) (int, string) {
	r := httptest.NewRecorder()
	s.routes().ServeHTTP(r, httptest.NewRequest("GET", path, nil))
	return r.Code, r.Body.String()
}

func TestHealthyRelease(t *testing.T) {
	s := &server{}
	for range 5 {
		if code, _ := get(s, "/?ms=1"); code != 200 {
			t.Fatalf("got %d", code)
		}
	}
	_, m := get(s, "/metrics")
	for _, want := range []string{`code="200",version="dev"} 5`, `code="500",version="dev"} 0`, `le="+Inf"} 5`} {
		if !strings.Contains(m, want) {
			t.Errorf("metrics are missing %s", want)
		}
	}
}

func TestBadRelease(t *testing.T) {
	if code, _ := get(&server{errorRate: 100}, "/"); code != 500 {
		t.Fatalf("got %d", code)
	}
}

func TestReadiness(t *testing.T) {
	s := &server{}
	if code, _ := get(s, "/readyz"); code != 503 {
		t.Errorf("not ready: got %d", code)
	}
	s.ready.Store(true)
	if code, _ := get(s, "/readyz"); code != 200 {
		t.Errorf("ready: got %d", code)
	}
}
