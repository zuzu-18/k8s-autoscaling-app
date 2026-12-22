// A small web app that burns CPU on request, so autoscaling and releases can be tested.
package main

import (
	"context"
	"encoding/json"
	"fmt"
	"log"
	"math/rand/v2"
	"net/http"
	"os"
	"os/signal"
	"strconv"
	"sync/atomic"
	"syscall"
	"time"
)

var version = "dev" // set at build time

var buckets = []float64{0.01, 0.025, 0.05, 0.1, 0.25, 0.5, 1}

type server struct {
	errorRate int // percent of requests that fail, to simulate a bad release
	host      string
	ready     atomic.Bool
	ok, bad   atomic.Int64
	counts    [8]atomic.Int64 // one per bucket, plus everything slower
	micros    atomic.Int64
}

func (s *server) work(w http.ResponseWriter, r *http.Request) {
	start := time.Now()
	ms, _ := strconv.Atoi(r.URL.Query().Get("ms"))
	for end := start.Add(time.Duration(min(max(ms, 0), 500)) * time.Millisecond); time.Now().Before(end); {
	}
	code := http.StatusOK
	if rand.IntN(100) < s.errorRate {
		code = http.StatusInternalServerError
		s.bad.Add(1)
	} else {
		s.ok.Add(1)
	}
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(code)
	json.NewEncoder(w).Encode(map[string]string{"version": version, "pod": s.host})

	took := time.Since(start)
	s.micros.Add(took.Microseconds())
	i := 0
	for i < len(buckets) && took.Seconds() > buckets[i] {
		i++
	}
	s.counts[i].Add(1)
}

// metrics writes the Prometheus text format. Both codes are always present, so an
// error rate can be calculated before the first error.
func (s *server) metrics(w http.ResponseWriter, _ *http.Request) {
	w.Header().Set("Content-Type", "text/plain; version=0.0.4")
	fmt.Fprintf(w, "# TYPE http_requests_total counter\n")
	fmt.Fprintf(w, "http_requests_total{code=\"200\",version=%q} %d\n", version, s.ok.Load())
	fmt.Fprintf(w, "http_requests_total{code=\"500\",version=%q} %d\n", version, s.bad.Load())
	fmt.Fprintf(w, "# TYPE http_request_duration_seconds histogram\n")
	var total int64
	for i, b := range buckets {
		total += s.counts[i].Load()
		fmt.Fprintf(w, "http_request_duration_seconds_bucket{le=\"%g\"} %d\n", b, total)
	}
	total += s.counts[len(buckets)].Load()
	fmt.Fprintf(w, "http_request_duration_seconds_bucket{le=\"+Inf\"} %d\n", total)
	fmt.Fprintf(w, "http_request_duration_seconds_sum %g\n", float64(s.micros.Load())/1e6)
	fmt.Fprintf(w, "http_request_duration_seconds_count %d\n", total)
}

func (s *server) routes() http.Handler {
	mux := http.NewServeMux()
	mux.HandleFunc("GET /{$}", s.work)
	mux.HandleFunc("GET /metrics", s.metrics)
	mux.HandleFunc("GET /healthz", func(w http.ResponseWriter, _ *http.Request) { fmt.Fprintln(w, "ok") })
	mux.HandleFunc("GET /readyz", func(w http.ResponseWriter, _ *http.Request) {
		if !s.ready.Load() {
			http.Error(w, "stopping", http.StatusServiceUnavailable)
			return
		}
		fmt.Fprintln(w, "ok")
	})
	return mux
}

func main() {
	s := &server{}
	s.errorRate, _ = strconv.Atoi(os.Getenv("ERROR_RATE"))
	s.host, _ = os.Hostname()
	s.ready.Store(true)
	srv := &http.Server{Addr: ":8080", Handler: s.routes(), ReadHeaderTimeout: 5 * time.Second}

	ctx, stop := signal.NotifyContext(context.Background(), syscall.SIGTERM, os.Interrupt)
	defer stop()
	go func() {
		if err := srv.ListenAndServe(); err != http.ErrServerClosed {
			log.Fatal(err)
		}
	}()
	log.Printf("version %s listening on :8080", version)

	// On shutdown, keep serving until Kubernetes has stopped sending traffic here.
	<-ctx.Done()
	s.ready.Store(false)
	time.Sleep(8 * time.Second)
	done, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	srv.Shutdown(done)
}
