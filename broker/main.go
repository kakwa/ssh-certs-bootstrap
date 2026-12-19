// Command exchange-broker is a tiny, throwaway key/certificate exchange
// broker for the Hetzner Cloud SSH host-key bootstrap example.
//
// The VM publishes its host public key to PUT /<uuid>/unsigned; OpenTofu
// reads it (GET), signs it locally, and uploads the result to
// PUT /<uuid>/signed; the VM polls GET /<uuid>/signed until it appears.
//
// The UUID is a short-lived, unguessable shared secret generated per stack by
// OpenTofu and injected into the guest via cloud-init. Blobs live only in
// memory with an aggressive TTL (10 minutes by default) and FIFO eviction, so
// nothing persists after the exchange completes or the process restarts.
package main

import (
	"context"
	"errors"
	"fmt"
	"io"
	"net/http"
	"os"
	"os/signal"
	"strconv"
	"syscall"
	"time"

	"github.com/google/uuid"
	"github.com/labstack/echo/v4"
	"github.com/labstack/echo/v4/middleware"
	"golang.org/x/time/rate"
)

const (
	defaultListenAddr   = ":8080"
	defaultTTL          = 10 * time.Minute
	defaultMaxBlobBytes = 16 * 1024 // ~5x a typical RSA-4096 key blob; plenty for pubkeys/certs
	defaultMaxEntries   = 10000
	defaultRateRPS      = 2.0
	defaultRateBurst    = 5
)

type config struct {
	listenAddr   string
	ttl          time.Duration
	maxBlobBytes int
	maxEntries   int
	rateRPS      float64
	rateBurst    int
	trustProxy   bool
}

func loadConfig() config {
	return config{
		listenAddr:   envString("LISTEN_ADDR", defaultListenAddr),
		ttl:          envDuration("BLOB_TTL", defaultTTL),
		maxBlobBytes: envInt("MAX_BLOB_BYTES", defaultMaxBlobBytes),
		maxEntries:   envInt("MAX_ENTRIES", defaultMaxEntries),
		rateRPS:      envFloat("RATE_LIMIT_RPS", defaultRateRPS),
		rateBurst:    envInt("RATE_LIMIT_BURST", defaultRateBurst),
		trustProxy:   envBool("TRUST_PROXY", false),
	}
}

func main() {
	cfg := loadConfig()
	store := NewStore(cfg.ttl, cfg.maxEntries)

	zlog, err := newZapLogger(envBool("LOG_DEV", false))
	if err != nil {
		fmt.Fprintf(os.Stderr, "init logger: %v\n", err)
		os.Exit(1)
	}
	defer zlog.Sync() //nolint:errcheck // best-effort flush on exit

	e := echo.New()
	e.HideBanner = true
	e.Logger = newZapEchoLogger(zlog)
	e.Use(ZapRequestLogger(zlog, cfg.trustProxy))
	e.Use(middleware.Recover())
	e.Use(middleware.RateLimiterWithConfig(middleware.RateLimiterConfig{
		Store: middleware.NewRateLimiterMemoryStoreWithConfig(middleware.RateLimiterMemoryStoreConfig{
			Rate:      rate.Limit(cfg.rateRPS),
			Burst:     cfg.rateBurst,
			ExpiresIn: cfg.ttl,
		}),
		IdentifierExtractor: func(c echo.Context) (string, error) {
			return clientIP(c, cfg.trustProxy), nil
		},
		DenyHandler: func(c echo.Context, _ string, _ error) error {
			return echo.NewHTTPError(http.StatusTooManyRequests, "rate limit exceeded")
		},
	}))

	e.GET("/healthz", func(c echo.Context) error {
		return c.NoContent(http.StatusOK)
	})

	// Exchange slots: the guest publishes "unsigned" (host public key),
	// OpenTofu publishes "signed" (signed host certificate).
	e.PUT("/:uuid/unsigned", putHandler(store, "unsigned", cfg.maxBlobBytes))
	e.GET("/:uuid/unsigned", getHandler(store, "unsigned"))
	e.PUT("/:uuid/signed", putHandler(store, "signed", cfg.maxBlobBytes))
	e.GET("/:uuid/signed", getHandler(store, "signed"))

	go func() {
		if err := e.Start(cfg.listenAddr); err != nil && !errors.Is(err, http.ErrServerClosed) {
			e.Logger.Fatal(err)
		}
	}()
	zlog.Sugar().Infow("exchange broker listening",
		"listen", cfg.listenAddr,
		"ttl", cfg.ttl.String(),
		"max_blob_bytes", cfg.maxBlobBytes,
		"max_entries", cfg.maxEntries,
		"rate_rps", cfg.rateRPS,
		"rate_burst", cfg.rateBurst,
		"trust_proxy", cfg.trustProxy,
	)

	quit := make(chan os.Signal, 1)
	signal.Notify(quit, syscall.SIGINT, syscall.SIGTERM)
	<-quit

	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	if err := e.Shutdown(ctx); err != nil {
		zlog.Sugar().Fatalw("shutdown failed", "error", err)
	}
}

// putHandler stores the request body under <uuid>/<slot>, rejecting blobs
// larger than maxBlobBytes.
func putHandler(store *Store, slot string, maxBlobBytes int) echo.HandlerFunc {
	return func(c echo.Context) error {
		id, err := parseUUID(c.Param("uuid"))
		if err != nil {
			return err
		}

		// Read one byte beyond the limit so an oversized upload is rejected
		// instead of silently truncated.
		body, err := io.ReadAll(io.LimitReader(c.Request().Body, int64(maxBlobBytes)+1))
		if err != nil {
			return echo.NewHTTPError(http.StatusBadRequest, "could not read body")
		}
		if len(body) == 0 {
			return echo.NewHTTPError(http.StatusBadRequest, "empty blob")
		}
		if len(body) > maxBlobBytes {
			return echo.NewHTTPError(http.StatusRequestEntityTooLarge,
				fmt.Sprintf("blob exceeds %d bytes", maxBlobBytes))
		}

		store.Put(id.String()+"/"+slot, body)
		return c.NoContent(http.StatusNoContent)
	}
}

// getHandler returns the blob stored under <uuid>/<slot>, or 404 when absent
// or expired.
func getHandler(store *Store, slot string) echo.HandlerFunc {
	return func(c echo.Context) error {
		id, err := parseUUID(c.Param("uuid"))
		if err != nil {
			return err
		}

		data := store.Get(id.String() + "/" + slot)
		if data == nil {
			return echo.NewHTTPError(http.StatusNotFound, "not found or expired")
		}
		return c.Blob(http.StatusOK, "application/octet-stream", data)
	}
}

func parseUUID(s string) (uuid.UUID, error) {
	id, err := uuid.Parse(s)
	if err != nil {
		return uuid.Nil, echo.NewHTTPError(http.StatusBadRequest, "invalid uuid")
	}
	return id, nil
}

func envString(key, def string) string {
	if v := os.Getenv(key); v != "" {
		return v
	}
	return def
}

func envInt(key string, def int) int {
	if v := os.Getenv(key); v != "" {
		if n, err := strconv.Atoi(v); err == nil {
			return n
		}
	}
	return def
}

func envFloat(key string, def float64) float64 {
	if v := os.Getenv(key); v != "" {
		if f, err := strconv.ParseFloat(v, 64); err == nil {
			return f
		}
	}
	return def
}

func envBool(key string, def bool) bool {
	if v := os.Getenv(key); v != "" {
		if b, err := strconv.ParseBool(v); err == nil {
			return b
		}
	}
	return def
}

func envDuration(key string, def time.Duration) time.Duration {
	if v := os.Getenv(key); v != "" {
		if d, err := time.ParseDuration(v); err == nil {
			return d
		}
	}
	return def
}
