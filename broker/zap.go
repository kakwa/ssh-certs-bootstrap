package main

import (
	"io"
	"net"
	"strings"
	"time"

	"github.com/labstack/echo/v4"
	glog "github.com/labstack/gommon/log"
	"go.uber.org/zap"
	"go.uber.org/zap/zapcore"
)

// newZapLogger builds the broker's logger. Production mode emits structured
// JSON at info level; dev mode (LOG_DEV=true) emits human-readable colorized
// logs at debug level.
func newZapLogger(dev bool) (*zap.Logger, error) {
	if dev {
		cfg := zap.NewDevelopmentConfig()
		cfg.EncoderConfig.EncodeLevel = zapcore.CapitalColorLevelEncoder
		return cfg.Build()
	}
	return zap.NewProductionConfig().Build()
}

// zapEchoLogger adapts a *zap.Logger to echo.Logger so every log emitted
// inside Echo (e.g. the Recover middleware, startup/shutdown messages) flows
// through zap.
type zapEchoLogger struct {
	z      *zap.SugaredLogger
	out    io.Writer
	prefix string
	level  glog.Lvl
}

func newZapEchoLogger(z *zap.Logger) *zapEchoLogger {
	return &zapEchoLogger{z: z.Sugar(), out: io.Discard, level: glog.INFO}
}

func (l *zapEchoLogger) Output() io.Writer     { return l.out }
func (l *zapEchoLogger) SetOutput(w io.Writer) { l.out = w }
func (l *zapEchoLogger) Prefix() string        { return l.prefix }
func (l *zapEchoLogger) SetPrefix(p string)    { l.prefix = p }
func (l *zapEchoLogger) Level() glog.Lvl       { return l.level }
func (l *zapEchoLogger) SetLevel(v glog.Lvl)   { l.level = v }
func (l *zapEchoLogger) SetHeader(h string)    {}

func (l *zapEchoLogger) Print(i ...interface{})                    { l.z.Info(i...) }
func (l *zapEchoLogger) Printf(format string, args ...interface{}) { l.z.Infof(format, args...) }
func (l *zapEchoLogger) Printj(j glog.JSON)                        { l.z.Infow("", jsonToArgs(j)...) }

func (l *zapEchoLogger) Debug(i ...interface{})                    { l.z.Debug(i...) }
func (l *zapEchoLogger) Debugf(format string, args ...interface{}) { l.z.Debugf(format, args...) }
func (l *zapEchoLogger) Debugj(j glog.JSON)                        { l.z.Debugw("", jsonToArgs(j)...) }

func (l *zapEchoLogger) Info(i ...interface{})                    { l.z.Info(i...) }
func (l *zapEchoLogger) Infof(format string, args ...interface{}) { l.z.Infof(format, args...) }
func (l *zapEchoLogger) Infoj(j glog.JSON)                        { l.z.Infow("", jsonToArgs(j)...) }

func (l *zapEchoLogger) Warn(i ...interface{})                    { l.z.Warn(i...) }
func (l *zapEchoLogger) Warnf(format string, args ...interface{}) { l.z.Warnf(format, args...) }
func (l *zapEchoLogger) Warnj(j glog.JSON)                        { l.z.Warnw("", jsonToArgs(j)...) }

func (l *zapEchoLogger) Error(i ...interface{})                    { l.z.Error(i...) }
func (l *zapEchoLogger) Errorf(format string, args ...interface{}) { l.z.Errorf(format, args...) }
func (l *zapEchoLogger) Errorj(j glog.JSON)                        { l.z.Errorw("", jsonToArgs(j)...) }

func (l *zapEchoLogger) Fatal(i ...interface{})                    { l.z.Fatal(i...) }
func (l *zapEchoLogger) Fatalf(format string, args ...interface{}) { l.z.Fatalf(format, args...) }
func (l *zapEchoLogger) Fatalj(j glog.JSON)                        { l.z.Fatalw("", jsonToArgs(j)...) }

func (l *zapEchoLogger) Panic(i ...interface{})                    { l.z.Panic(i...) }
func (l *zapEchoLogger) Panicf(format string, args ...interface{}) { l.z.Panicf(format, args...) }
func (l *zapEchoLogger) Panicj(j glog.JSON)                        { l.z.Panicw("", jsonToArgs(j)...) }

func jsonToArgs(j glog.JSON) []interface{} {
	args := make([]interface{}, 0, len(j)*2)
	for k, v := range j {
		args = append(args, k, v)
	}
	return args
}

// ZapRequestLogger is a middleware that logs one structured entry per request
// (method, uri, client, status, latency, sizes, and any handler error). It is
// registered outermost so rate-limited and panicked requests are logged too.
func ZapRequestLogger(z *zap.Logger, trustProxy bool) echo.MiddlewareFunc {
	return func(next echo.HandlerFunc) echo.HandlerFunc {
		return func(c echo.Context) error {
			start := time.Now()
			err := next(c)
			res := c.Response()

			fields := []zap.Field{
				zap.String("method", c.Request().Method),
				zap.String("uri", c.Request().RequestURI),
				zap.String("client", clientIP(c, trustProxy)),
				zap.Int("status", res.Status),
				zap.Duration("latency", time.Since(start)),
				zap.Int64("req_bytes", c.Request().ContentLength),
				zap.Int64("res_bytes", res.Size),
			}
			if err != nil {
				fields = append(fields, zap.NamedError("error", err))
			}
			z.Info("request", fields...)
			return err
		}
	}
}

// clientIP determines the client identity for logging and rate limiting.
// When trustProxy is false the socket address is used and forwarding headers are
// ignored, so clients cannot spoof their identity; enable it only when the broker
// runs behind a proxy that sanitizes X-Forwarded-For/X-Real-IP.
func clientIP(c echo.Context, trustProxy bool) string {
	if trustProxy {
		if fwd := c.Request().Header.Get("X-Forwarded-For"); fwd != "" {
			// Left-most entry is the original client.
			if idx := strings.Index(fwd, ","); idx > 0 {
				fwd = fwd[:idx]
			}
			if ip := strings.TrimSpace(fwd); ip != "" {
				return ip
			}
		}
		if real := strings.TrimSpace(c.Request().Header.Get("X-Real-IP")); real != "" {
			return real
		}
	}

	host, _, err := net.SplitHostPort(c.Request().RemoteAddr)
	if err != nil {
		return c.Request().RemoteAddr
	}
	return host
}

// Ensure the compile-time contract holds.
var _ echo.Logger = (*zapEchoLogger)(nil)
